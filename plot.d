module plot;

import std.array : join, split;
import std.exception : enforce;
import std.file : exists;
import std.format : format;
import std.getopt : getopt;
import std.path : absolutePath;
import std.process : pipeProcess, Redirect, wait;
import std.stdio : File, stderr;
import std.string : indexOf, replace, startsWith, strip;

private string cpuName()
{
    if (exists("/proc/cpuinfo"))
        foreach (line; File("/proc/cpuinfo").byLineCopy)
            if (line.startsWith("model name"))
                return line[line.indexOf(':') + 1 .. $].strip;
    return "Copy throughput";
}

// Quote gnuplot strings and pass commands directly to gnuplot.
private string quote(string s)
{
    return "'" ~ s.replace("'", "''").replace("\n", " ").replace("\r", " ") ~ "'";
}

private struct Series
{
    string source;
    string title;
    int style;
}

// Use the header so filenames and argument order do not determine the labels.
private Series readSeries(string path, string field)
{
    const source = quote(absolutePath(path));
    switch (field)
    {
        case "memcpy(GB/s)":    return Series(source, "Platform memcpy", 1);
        case "memcpyD(GB/s)":   return Series(source, "memcpyD", 2);
        case "assignGCC(GB/s)": return Series(source, "GCC assignment", 3);
        case "assignDMD(GB/s)": return Series(source, "DMD assignment", 4);
        default: throw new Exception("Unknown throughput column in " ~ path);
    }
}

int main(string[] args)
{
    string output, title;
    getopt(args, "output", &output, "title", &title);
    if (args.length < 2 || args.length > 5)
    {
        stderr.writeln("Usage: rdmd plot.d [--output=chart.png] [--title=CPU] data.txt [more data files...]");
        return 1;
    }

    bool bestOfThree = true;
    Series[] series;
    foreach (path; args[1 .. $])
    {
        auto file = File(path);
        const header = file.readln.strip.split;
        enforce(header.length >= 2 && header[0] == "size(bytes)", "Invalid header in " ~ path);
        auto item = readSeries(path, header[1]);
        foreach (other; series)
            enforce(other.style != item.style, "Duplicate series: " ~ item.title);
        series ~= item;
        const combined = header[2 .. $] == ["run1", "run2", "run3"];
        enforce(header.length == 2 || combined, "Unexpected columns in " ~ path);
        if (!combined) bestOfThree = false;
    }

    auto gp = pipeProcess(["gnuplot", "-persist"], Redirect.stdin);
    auto script = gp.stdin;
    if (output.length)
    {
        script.writeln("set term pngcairo size 2025,1100 noenhanced font 'Lato,10' fontscale 1.8 linewidth 1.8");
        script.writeln("set output ", quote(absolutePath(output)));
    }
    else
        script.writeln("set term qt size 1125,610 noenhanced font 'Lato,10'");

    script.writeln("heading = ", quote(title.length ? title : cpuName()));
    const subtitle = bestOfThree
        ? "Best of 3 runs per size   ·   Mean of 16 offset pairs per run"
        : "Copy throughput by size";
    script.writeln("subtitle = ", quote(subtitle));

    script.writeln(`
        set datafile columnheaders
        ink = "#142E45"
        muted = "#425970"
        set lmargin at screen 0.092
        set rmargin at screen 0.956
        set tmargin at screen 0.775
        set bmargin at screen 0.135
        set label 1 heading at screen 0.04,0.937 left font "Lato Bold,16" tc rgb ink
        set label 2 subtitle at screen 0.041,0.878 left tc rgb muted
        set key at screen 0.51,0.819 center center horizontal reverse Left maxrows 1 samplen 2.3 width 0 font "Lato Bold,10" tc rgb ink
        set border 3 back lw 1 lc rgb "#8FA3B6"
        set grid xtics ytics back lt 1 lc rgb "#DFE7EF" lw 0.75
        set tics nomirror out scale 0.55 textcolor rgb muted
        set logscale x 2
        set autoscale xfix
        set offsets graph 0.005,graph 0.005,graph 0.025,0
        set xtics ("1 B" 1, "4 B" 4, "16 B" 16, "64 B" 64, "256 B" 256, \
                   "1 KiB" 1024, "4 KiB" 4096, "16 KiB" 16384, "64 KiB" 65536, "256 KiB" 262144, \
                   "1 MiB" 1048576, "4 MiB" 4194304, "24 MiB" 25165824, "128 MiB" 134217728, \
                   "512 MiB" 536870912, "2 GiB" 2147483648) offset 0,-0.25
        set yrange [0:*]
        set xlabel "Copy size (log scale)" font "Lato Bold,11" tc rgb ink offset 0,-0.6
        set ylabel "Throughput (GB/s)" font "Lato Bold,11" tc rgb ink offset -0.6,0
        set style line 1 lc rgb "#354C61" lw 2 dt (12,7) pt 13 ps 1.05
        set style line 2 lc rgb "#0065AF" lw 2.4 pt 5 ps 0.95
        set style line 3 lc rgb "#00806C" lw 2.1 pt 9 ps 1.1
        set style line 4 lc rgb "#8749A4" lw 2 dt (5,5) pt 11 ps 1.05
        marker(n) = ((int(n) & (int(n)-1)) == 0 || n == 25165824 ? n : 1/0)
    `);
    // Draw all lines before the markers so nearby curves remain distinguishable.
    string[] curves;
    foreach (s; series)
        curves ~= format("%s using 1:2 with lines ls %s notitle", s.source, s.style);
    foreach (s; series)
        curves ~= format("%s using (marker($1)):2 with points ls %s notitle", s.source, s.style);
    foreach (s; series)
        curves ~= format("keyentry with linespoints ls %s title %s", s.style, quote(s.title));
    script.writeln("plot ", curves.join(", "));
    script.close();
    return wait(gp.pid);
}
