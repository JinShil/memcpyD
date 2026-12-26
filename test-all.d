/// Run from the repository root with dmd -run test-all.d [--range=FIRST:LAST].
module test_all;

import benchmarks.sizes : SizeRange, benchmarkSizes, parseRange;
import std.algorithm : canFind, filter;
import std.array : array, join, split;
import std.conv : to;
import std.exception : enforce;
import std.file : mkdirRecurse;
import std.format : format;
import std.getopt : defaultGetoptPrinter, getopt;
import std.math : isFinite;
import std.process : spawnProcess, wait;
import std.stdio : File, stderr, stdin, stdout, writeln;

private enum drivers = ["memcpy", "memcpyd", "gcc", "dmd"];

// Check the driver's averages even when plotting is disabled.
private size_t[] readSizes(string path)
{
    auto data = File(path);
    const header = data.readln().split;
    enum methods = ["memcpy(GB/s)", "memcpyD(GB/s)", "assignGCC(GB/s)", "assignDMD(GB/s)"];
    enforce(header.length == 2 && header[0] == "size(bytes)" && methods.canFind(header[1]),
        "Invalid benchmark header in " ~ path);

    size_t[] sizes;
    foreach (line; data.byLineCopy)
    {
        const row = line.split;
        enforce(row.length == 2, "Expected a size and throughput in " ~ path);
        const bytes = row[0].to!size_t;
        const rate = row[1].to!double;
        enforce(bytes > 0 && (!sizes.length || bytes > sizes[$ - 1]),
            "Expected one average per size in increasing order in " ~ path);
        enforce(rate.isFinite && rate > 0, "Invalid throughput in " ~ path);
        sizes ~= bytes;
    }
    enforce(sizes.length, "No measurements in " ~ path);
    return sizes;
}

int main(string[] args)
{
    try
    {
        bool dryRun, noPlot;
        string range;
        auto options = getopt(args,
            "range", "Run only compiled sizes from FIRST through LAST bytes (inclusive).", &range,
            "dry-run", "Print all commands without running them or writing files.", &dryRun,
            "no-plot", "Skip the interactive comparison chart.", &noPlot);
        if (options.helpWanted || args.length != 1)
        {
            defaultGetoptPrinter("dmd -run test-all.d [--range=FIRST:LAST] [--dry-run] [--no-plot]", options.options);
            return options.helpWanted ? 0 : 1;
        }

        const requested = range is null ? SizeRange.init : parseRange(range);
        // Keep partial runs separate so a short sweep cannot erase a full one.
        const output = "benchmarks/local/" ~ (range is null ? "" :
            format("%s-%s/", requested.first, requested.last));
        enum alignments = [1, 16, 32];
        size_t[][size_t] plan;
        foreach (alignment; alignments)
        {
            auto sizes = benchmarkSizes(alignment)
                .filter!(n => requested.first <= n && n <= requested.last).array;
            if (sizes.length) plan[alignment] = sizes;
        }
        enforce(plan.length, "No compiled size matches the requested range");

        File log;
        if (!dryRun)
        {
            mkdirRecurse(output);
            mkdirRecurse(output ~ "offsets/");
            log = File(output ~ "commands.txt", "w");
        }

        // Display the same argument list we pass to the child process.
        void run(string[] command, string destination = null)
        {
            auto line = command.join(" ");
            if (destination.length) line ~= " > " ~ destination;
            writeln(line);
            if (dryRun) return;

            stdout.flush();
            log.writeln(line);
            log.flush();
            auto result = destination.length ? File(destination, "w") : stdout;
            const status = wait(spawnProcess(command, stdin, result));
            if (status != 0)
                throw new Exception(format("Command exited with status %s: %s", status, line));
        }

        run(["dmd", "-unittest", "-main", "-run", "benchmarks/sizes.d"]);
        run(["dmd", "-mcpu=native", "-unittest", "-main", "-run", "memcpyd.d"]);
        run(["dmd", "-mcpu=native", "-unittest", "memcpyd.d", "-run", "test-memcpyd.d"]);
        run(["dmd", "-mcpu=native", "-unittest", "-run", "test-memcpy.d"]);
        run(["dmd", "-mcpu=native", "-unittest", "-run", "test-dmd.d"]);
        if (!noPlot) run(["dmd", "-unittest", "-run", "plot.d"]);

        // Keep type alignment separate from the 16 pointer offset pairs.
        // The additional builds exercise the 16-byte and no-prefix AVX loops.
        foreach (a; alignments)
        {
            if (a !in plan) continue;
            const alignment = a == 1 ? "" : a.to!string;
            const dir = alignment.length ? output ~ "align" ~ alignment ~ "/" : output;
            if (!dryRun) mkdirRecurse(dir);
            foreach (driver; drivers)
            {
                const name = "test-" ~ driver;
                const gcc = driver == "gcc";
                auto build = gcc ? ["gcc", "-std=c11", "-O3", "-march=native"]
                                 : ["dmd", "-O", "-inline", "-mcpu=native"];
                if (alignment.length)
                    build ~= (gcc ? "-D" : "-version=") ~ "BenchmarkAlign" ~ alignment;
                if (gcc)
                    build ~= ["-o", dir ~ name, name ~ ".c"];
                else
                    build ~= ["-of=" ~ dir ~ name, name ~ ".d"];
                if (driver == "memcpyd") build ~= "memcpyd.d";
                run(build);
            }

            // Run each driver once. The byte-aligned pass also saves the
            // individual offset measurements used to draw the chart.
            string[] results;
            foreach (driver; drivers)
            {
                const file = dir ~ driver ~ ".txt";
                auto command = [dir ~ "test-" ~ driver, "average"];
                if (range !is null)
                    command ~= "--range=" ~ range;
                if (!alignment.length)
                    command ~= "--offsets=" ~ dir ~ "offsets/" ~ driver ~ ".txt";
                run(command, file);
                results ~= file;
                if (dryRun) continue;

                enforce(readSizes(file) == plan[a], "Unexpected benchmark sizes in " ~ file);
            }
            // Only the byte-aligned sweep spans the full size range.
            if (!alignment.length && !noPlot)
                run(["dmd", "-run", "plot.d", "--offsets=" ~ output ~ "offsets",
                     "--output=" ~ output ~ "comparison.html"] ~ results);
        }
        return 0;
    }
    catch (Exception e)
    {
        stderr.writeln(e.msg);
        return 1;
    }
}
