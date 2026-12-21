/// Run from the repository root with dmd -run test-all.d [--dry-run] [--no-plot].
module test_all;

import std.array : join, split;
import std.file : mkdirRecurse;
import std.format : format;
import std.getopt : defaultGetoptPrinter, getopt;
import std.process : spawnProcess, wait;
import std.stdio : File, stderr, stdin, stdout, writeln;

private enum output = "benchmarks/local/";
private enum drivers = ["memcpy", "memcpyd", "gcc", "dmd"];

int main(string[] args)
{
    try
    {
        bool dryRun, noPlot;
        auto options = getopt(args,
            "dry-run", "Print all commands without running them or writing files.", &dryRun,
            "no-plot", "Skip the graph and run without Gnuplot.", &noPlot);
        if (options.helpWanted || args.length != 1)
        {
            defaultGetoptPrinter("dmd -run test-all.d [--dry-run] [--no-plot]", options.options);
            return options.helpWanted ? 0 : 1;
        }

        File log;
        if (!dryRun)
        {
            mkdirRecurse(output);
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

        run(["dmd", "-mcpu=native", "-unittest", "-main", "-run", "memcpyd.d"]);
        run(["dmd", "-mcpu=native", "-unittest", "memcpyd.d", "-run", "test-memcpyd.d"]);
        run(["dmd", "-mcpu=native", "-unittest", "-run", "test-memcpy.d"]);
        run(["dmd", "-mcpu=native", "-unittest", "-run", "test-dmd.d"]);

        // Keep type alignment separate from the 16 pointer offset pairs.
        // The additional builds exercise the 16-byte and no-prefix AVX loops.
        foreach (alignment; ["", "16", "32"])
        {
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

            // Interleave the drivers, running only one benchmark at a time.
            string[] expectedSizes;
            foreach (round; ["1", "2", "3"])
            {
                foreach (driver; drivers)
                {
                    const file = dir ~ driver ~ "-" ~ round ~ ".txt";
                    run([dir ~ "test-" ~ driver, "average"], file);
                    if (dryRun) continue;

                    // Catch any divergence between the D and C size lists.
                    auto data = File(file);
                    data.readln(); // header
                    string[] sizes;
                    foreach (row; data.byLineCopy)
                        sizes ~= row.split[0];
                    if (!expectedSizes.length) expectedSizes = sizes;
                    if (!sizes.length || sizes != expectedSizes)
                        throw new Exception("Unexpected benchmark sizes in " ~ file);
                }
            }

            string[] results;
            foreach (driver; drivers)
            {
                const base = dir ~ driver;
                run(["dmd", "-run", "benchmarks/best.d", base ~ "-1.txt", base ~ "-2.txt", base ~ "-3.txt"],
                    base ~ ".txt");
                results ~= base ~ ".txt";
            }
            // Only the byte-aligned sweep spans the full size range.
            if (!alignment.length && !noPlot)
                run(["dmd", "-run", "plot.d", "--output=" ~ output ~ "comparison.png"] ~ results);
        }
        return 0;
    }
    catch (Exception e)
    {
        stderr.writeln(e.msg);
        return 1;
    }
}
