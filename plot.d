/// Generate a self-contained HTML chart or its static SVG preview.
module plot;

import std.algorithm : all, max, min;
import std.array : split;
import std.conv : to;
import std.exception : enforce;
import std.file : exists;
import std.format : format;
import std.getopt : defaultGetoptPrinter, getopt;
import std.math : abs, ceil, floor, isFinite, log2, log10, pow;
import std.path : baseName, buildPath, extension;
import std.range : empty, front, popFront;
import std.stdio : File, stderr, stdout;
import std.string : indexOf, replace, startsWith, strip;

private enum MiB = 1UL << 20;
private enum reverseSample = 32 * MiB - 256;

private string cpuName()
{
    if (exists("/proc/cpuinfo"))
        foreach (line; File("/proc/cpuinfo").byLineCopy)
            if (line.startsWith("model name"))
                return line[line.indexOf(':') + 1 .. $].strip;
    return "Copy throughput";
}

private string xmlText(string s)
{
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
}

private struct Style
{
    string name, label, color, dash;
}

// The header selects both the label and the style, regardless of argument order.
private enum styles = [
    Style("memcpy", "Platform memcpy", "#354C61", "12 7"),
    Style("memcpyD", "memcpyD", "#0065AF", "none"),
    Style("assignGCC", "GCC assignment", "#00806C", "none"),
    Style("assignDMD", "DMD assignment", "#8749A4", "5 5")
];

private struct Bounds
{
    double lower = double.infinity;
    double upper = 0;
    size_t count;
    size_t[] lowerRows, upperRows;

    void add(double rate)
    {
        if (rate < lower)
        {
            lower = rate;
            lowerRows = null;
        }
        if (rate > upper)
        {
            upper = rate;
            upperRows = null;
        }
        // Keep every tie at the precision saved by the driver.
        if (rate == lower) lowerRows ~= count;
        if (rate == upper) upperRows ~= count;
        ++count;
    }
}

// Both drivers hold the destination fixed while cycling through the four
// source offsets. Row numbers restart at zero for each copy size.
private uint[][] offsetPairs(const(size_t)[] rows, uint alignment)
{
    const offsets = alignment == 1 ? [0u, 1u, 32u, 63u]
                                  : [0u, alignment, 2 * alignment, 3 * alignment];
    uint[][] pairs;
    foreach (row; rows)
        pairs ~= [offsets[row / offsets.length], offsets[row % offsets.length]];
    return pairs;
}

private struct Sample
{
    ulong bytes;
    Bounds range;
}

private struct Series
{
    Style style;
    Sample[] samples;
}

private Series parseSeries(R)(string path, R lines)
{
    enforce(!lines.empty, "Empty file: " ~ path);
    const header = lines.front.split;
    lines.popFront();
    enforce(header.length == 2 && header[0] == "size(bytes)", "Invalid header in " ~ path);

    Series series;
    foreach (style; styles)
        if (header[1] == style.name ~ "(GB/s)")
            series.style = style;
    enforce(series.style.name.length, "Unknown throughput column in " ~ path);

    foreach (line; lines)
    {
        const row = line.split;
        if (!row.length) continue;
        enforce(row.length == header.length, "Unexpected columns in " ~ path);
        const bytes = row[0].to!ulong;
        enforce(bytes > 0, "Invalid copy size in " ~ path);
        if (!series.samples.length || bytes > series.samples[$ - 1].bytes)
            series.samples ~= Sample(bytes);
        else
            enforce(bytes == series.samples[$ - 1].bytes,
                "Expected sizes in increasing order in " ~ path);

        const rate = row[1].to!double;
        enforce(rate.isFinite && rate >= 0, "Invalid measurement in " ~ path);
        series.samples[$ - 1].range.add(rate);
    }
    enforce(series.samples.length, "No measurements in " ~ path);
    return series;
}

unittest
{
    import std.exception : assertThrown;

    enum header = "size(bytes) memcpyD(GB/s)";
    auto raw = parseSeries("raw", [header, "8 4.5", "8 5", "8 2", "16 7"]);
    assert(raw.samples.length == 2);
    assert(raw.samples[0].range == Bounds(2, 5, 3, [2], [1]));
    assert(raw.samples[1].range == Bounds(7, 7, 1, [0], [0]));
    auto averages = parseSeries("averages", [header, "8 4.5", "16 7"]);
    assert(averages.samples[0].range == Bounds(4.5, 4.5, 1, [0], [0]));
    Bounds tied;
    foreach (rate; [5, 2, 5, 1, 2, 2, 7, 4, 5, 6, 3, 1, 2, 5, 2, 7])
        tied.add(rate);
    assert(offsetPairs(tied.lowerRows, 1) == [[0, 63], [32, 63]]);
    assert(offsetPairs(tied.upperRows, 1) == [[1, 32], [63, 63]]);
    assert(offsetPairs(tied.upperRows, 16) == [[16, 32], [48, 48]]);
    assert(offsetPairs(tied.upperRows, 32) == [[32, 64], [96, 96]]);
    assertThrown(parseSeries("bad", [header ~ " extra", "8 1 2"]));
    assertThrown(parseSeries("bad", [header, "8 1 2"]));
    assertThrown(parseSeries("bad", [header, "8 1", "1 4"]));
    assertThrown(parseSeries("bad", [header, "0 1"]));
    assertThrown(parseSeries("bad", [header, "8 nan"]));
}

// Check that the offset measurements match the driver's per-size averages.
private Series loadSeries(string path, string offsets)
{
    auto series = parseSeries(path, File(path).byLineCopy);
    if (!offsets.length) return series;

    const file = buildPath(offsets, baseName(path));
    auto raw = parseSeries(file, File(file).byLineCopy);
    enforce(raw.style.name == series.style.name
        && raw.samples.length == series.samples.length, "Mismatched offset data for " ~ path);
    foreach (i, p; raw.samples)
    {
        const average = series.samples[i];
        enforce(average.range.count == 1 && p.bytes == average.bytes && p.range.count == 16,
            format("Expected 16 offset pairs per size for %s at %s bytes", path, p.bytes));
        enforce(p.range.lower <= average.range.lower && average.range.lower <= p.range.upper,
            format("Average outside offset range for %s at %s bytes", path, p.bytes));
    }
    return raw;
}

private string rangeLabel(const(Series)[] series)
{
    if (series.all!(s => s.samples.all!(p => p.range.count == 16))) return "16 offset pairs";
    if (series.all!(s => s.samples.all!(p => p.range.count == 1))) return "One rate per size";
    return "Measurements";
}

private string sizeLabel(ulong bytes)
{
    if (bytes == reverseSample) return "32 MiB − 256 B";
    foreach (i, unit; ["GiB", "MiB", "KiB", "B"])
    {
        const scale = 1UL << (30 - 10 * i);
        if (bytes % scale == 0) return format("%s %s", bytes / scale, unit);
    }
    assert(0);
}

// Choose one of 1, 2, 5 times a power of ten, aiming for six intervals.
private double tickStep(double peak)
{
    const target = peak / 6;
    const scale = pow(10.0, floor(log10(target)));
    foreach (factor; [1, 2, 5, 10])
        if (factor * scale >= target) return factor * scale;
    assert(0);
}

private void drawSvg(File svg, string title, ulong streamBytes, const(Series)[] series)
{
    enum width = 2025, height = 1100;
    enum left = 186, right = 1935, top = 248, bottom = 951;
    ulong first = ulong.max, last;
    double peak = 0;
    foreach (ref s; series)
    {
        foreach (p; s.samples)
        {
            first = min(first, p.bytes);
            last = max(last, p.bytes);
            peak = max(peak, p.range.upper);
        }
    }

    const low = log2(cast(double) first);
    const span = log2(cast(double) last) - low;
    const step = peak > 0 ? tickStep(peak) : 1.0;
    const intervals = max(1, cast(int) ceil(peak * 1.025 / step));
    double x(ulong bytes)
    {
        // Leave space for the full marker at each end of the log axis.
        if (span == 0) return (left + right) / 2.0;
        return left + 9 + (log2(cast(double) bytes) - low) / span * (right - left - 18);
    }
    double y(double rate)
    {
        return bottom - rate / (step * intervals) * (bottom - top);
    }

    const source = rangeLabel(series);
    const subtitle = source == "One rate per size" ? "Copy throughput by size" : "Minimum and maximum   ·   " ~ source;
    const heading = xmlText(title);
    svg.writefln(`<svg xmlns="http://www.w3.org/2000/svg" width="%1$s" height="%2$s" viewBox="0 0 %1$s %2$s"
     role="img" aria-labelledby="title description" font-family="Lato, Arial, sans-serif" font-size="24" fill="#142E45">`,
        width, height);
    svg.writeln(`<title id="title">`, heading, `</title>`);
    svg.writeln(`<desc id="description">Throughput in GB/s by copy size on a logarithmic scale. `, subtitle, `</desc>`);
    svg.writeln(`<rect width="100%" height="100%" fill="white"/>`);
    svg.writeln(`<text x="81" y="84" font-size="38" font-weight="bold" xml:space="preserve">`, heading, `</text>`);
    svg.writeln(`<text x="83" y="143" fill="#425970" xml:space="preserve">`, subtitle, `</text>`);

    svg.writeln(`<g id="axes" fill="#425970" stroke="#DFE7EF" stroke-width="1.4">`);
    foreach (i; 0 .. intervals + 1)
    {
        const rate = i * step;
        svg.writefln(`  <g transform="translate(%s %.2f)">
    <path d="M0 0h%s"/><path d="M0 0h-6" stroke="#8FA3B6"/>
    <text x="-20" y="8" text-anchor="end" stroke="none">%g</text>
  </g>`, left, y(rate), right - left, rate);
    }

    void xTick(ulong bytes)
    {
        svg.writefln(`  <g transform="translate(%.4f %s)">
    <path d="M0 0V%s"/><path d="M0 0v6" stroke="#8FA3B6"/>
    <text y="51" text-anchor="middle" stroke="none">%s</text>
  </g>`, x(bytes), bottom, top - bottom, sizeLabel(bytes));
    }

    // Leave enough space for labels such as "512 MiB". The streaming
    // threshold takes priority over nearby powers of two.
    enum tickSpacing = 108;
    const showStream = first <= streamBytes && streamBytes <= last;
    double previous = -tickSpacing;
    foreach (bit; 0 .. 64)
    {
        const bytes = 1UL << bit;
        if (bytes < first || bytes > last) continue;
        if (x(bytes) - previous < tickSpacing
            || (showStream && abs(x(bytes) - x(streamBytes)) < tickSpacing))
            continue;
        xTick(bytes);
        previous = x(bytes);
    }
    if (showStream) xTick(streamBytes);
    else if (previous < 0) xTick(first);
    svg.writefln(`  <path d="M%s %sV%sH%s" fill="none" stroke="#8FA3B6" stroke-width="1.8"/>
</g>`, left, top, bottom, right);
    svg.writeln(`<g text-anchor="middle" font-size="26" font-weight="bold">
  <text x="1060" y="1057">Copy size (log scale)</text>
  <text transform="translate(101 600) rotate(-90)">Throughput (GB/s)</text>
</g>`);

    svg.writeln(`<g id="legend" font-size="22" font-weight="bold">`);
    foreach (i, ref s; series)
    {
        const st = s.style;
        const start = (width - (series.length - 1) * 300) / 2 - 110 + i * 300;
        svg.writefln(`  <g transform="translate(%s 199)">
    <rect y="-6" width="40" height="12" fill="%s" fill-opacity=".17"/>
    <path d="M0 -6h40M0 6h40" stroke="%s" stroke-width="2.2" stroke-dasharray="%s"/>
    <text x="53" y="8">%s</text>
  </g>`, start, st.color, st.color, st.dash, st.label);
    }
    svg.writeln(`</g>`);

    // Paint the fills first. There is no centre line through a range.
    foreach (ref s; series)
    {
        if (s.samples.length < 2) continue;
        svg.writefln(`<polygon fill="%s" fill-opacity=".17" points="`, s.style.color);
        foreach (p; s.samples)
            svg.writef(" %.8f,%.4f", x(p.bytes), y(p.range.upper));
        svg.writeln();
        foreach_reverse (p; s.samples)
            svg.writef(" %.8f,%.4f", x(p.bytes), y(p.range.lower));
        svg.writeln(`"/>`);
    }
    svg.writeln(`<g id="curves" fill="none" stroke-linejoin="round">`);
    foreach (ref s; series)
    {
        const st = s.style;
        svg.writefln(`  <g id="%s" stroke="%s" stroke-width="2.2" stroke-dasharray="%s">`,
            st.name, st.color, st.dash);
        foreach (upper; [false, true])
        {
            svg.writef(`    <polyline points="`);
            foreach (p; s.samples)
                svg.writef(" %.8f,%.4f", x(p.bytes), y(upper ? p.range.upper : p.range.lower));
            svg.writeln(`"/>`);
        }
        if (s.samples.length == 1)
        {
            const p = s.samples[0];
            svg.writefln(`    <path d="M%.2f %.2fV%.2f" stroke-linecap="round" stroke-dasharray="none"/>`,
                x(p.bytes), y(p.range.upper), y(p.range.lower));
        }
        svg.writeln(`  </g>`);
    }
    svg.writeln(`</g>`);
    // This measurement and 32 MiB are almost coincident on the log axis.
    foreach (ref s; series)
        if (s.style.name == "memcpy" && series.length > 1)
            foreach (p; s.samples)
                if (p.bytes == reverseSample)
                {
                    const room = right - x(p.bytes) > 180;
                    svg.writefln(`<text x="%.2f" y="%.2f" text-anchor="%s" fill="#425970" font-size="22" font-weight="bold">%s</text>`,
                        x(p.bytes) + (room ? 15 : -15), y(p.range.lower) - 14,
                        room ? "start" : "end", sizeLabel(p.bytes));
                }
    svg.writeln(`</svg>`);
}

private void drawHtml(File output, string title, ulong streamBytes, const(Series)[] series, uint alignment)
{
    import benchmarks.chart : page;
    import std.json : JSONValue;

    // Only fixed series identifiers and numeric measurements enter the script.
    // Keep the user-provided title in escaped HTML text.
    JSONValue data;
    data["stream"] = streamBytes;
    data["source"] = rangeLabel(series);
    JSONValue[] lines;
    foreach (ref s; series)
    {
        JSONValue line;
        line["id"] = s.style.name;
        line["label"] = s.style.label;
        line["color"] = s.style.color;
        JSONValue[] points;
        foreach (p; s.samples)
        {
            auto point = [JSONValue(p.bytes), JSONValue(p.range.lower), JSONValue(p.range.upper)];
            // An average or a partial set of rows cannot identify the offsets.
            if (p.range.count == 16)
            {
                point ~= JSONValue(offsetPairs(p.range.lowerRows, alignment));
                point ~= JSONValue(offsetPairs(p.range.upperRows, alignment));
            }
            points ~= JSONValue(point);
        }
        line["points"] = points;
        lines ~= line;
    }
    data["series"] = lines;
    output.writeln(`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">`);
    output.writeln(`<title>`, xmlText(title), `</title>`);
    output.writeln(`<script type="application/json" id="data">`, data.toString(), `</script>`);
    output.write(page);
}

int main(string[] args)
{
    try
    {
        string output = "comparison.html", title, offsets;
        uint streamMiB = 30, alignment = 1;
        auto options = getopt(args,
            "output", "HTML path (default comparison.html), .svg for a preview, or - for standard output.", &output,
            "offsets", "Plot the 16 offset pairs from files matching the average filenames in this directory.", &offsets,
            "alignment", "Type alignment in bytes for the offset pairs (1, 16 or 32, default 1).", &alignment,
            "title", "Chart heading (default CPU name).", &title,
            "stream-mib", "Full streaming threshold in MiB (default 30).", &streamMiB);
        if (options.helpWanted || args.length < 2 || args.length > styles.length + 1)
        {
            defaultGetoptPrinter("dmd -run plot.d [options] data.txt [more data files...]", options.options);
            return options.helpWanted ? 0 : 1;
        }
        enforce(streamMiB > 0 && streamMiB < 2048, "Streaming threshold must be between 1 and 2047 MiB");
        enforce(alignment == 1 || alignment == 16 || alignment == 32, "Expected an alignment of 1, 16 or 32 bytes");

        Series[] series;
        foreach (path; args[1 .. $])
        {
            auto item = loadSeries(path, offsets);
            foreach (ref other; series)
                enforce(other.style.name != item.style.name, "Duplicate series: " ~ item.style.label);
            series ~= item;
        }
        auto destination = output == "-" ? stdout : File(output, "w");
        if (!title.length) title = cpuName();
        if (output.extension == ".svg")
            drawSvg(destination, title, streamMiB * MiB, series);
        else
            drawHtml(destination, title, streamMiB * MiB, series, alignment);
        destination.flush();
        return 0;
    }
    catch (Exception e)
    {
        stderr.writeln(e.msg);
        return 1;
    }
}
