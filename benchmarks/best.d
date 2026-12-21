// Combine three complete runs of the same benchmark in average mode.
// Keep the original rates after the best throughput for each size.
import std.algorithm : all, canFind, map;
import std.array : array, split;
import std.conv : to;
import std.exception : enforce;
import std.file : readText;
import std.math : isFinite;
import std.stdio : write, writeln;
import std.string : splitLines;

void main(string[] args)
{
    enforce(args.length == 4, "Usage: rdmd benchmarks/best.d run1.txt run2.txt run3.txt");
    auto runs = args[1 .. $].map!(file => file.readText.splitLines).array;
    enforce(runs[0].length > 1 && runs.all!(run =>
        run.length == runs[0].length && run[0] == runs[0][0]), "Expected matching benchmark files");

    const header = runs[0][0];
    const fields = header.split;
    enum methods = ["memcpy(GB/s)", "memcpyD(GB/s)", "assignGCC(GB/s)", "assignDMD(GB/s)"];
    enforce(fields.length == 2 && fields[0] == "size(bytes)" && methods.canFind(fields[1]),
            "Unknown benchmark columns");
    writeln(header, " run1 run2 run3");
    size_t previous;
    foreach (i; 1 .. runs[0].length)
    {
        auto rows = runs.map!(run => run[i].split).array;
        enforce(rows.all!(row => row.length == 2 && row[0] == rows[0][0]),
                "Expected the same sizes in all three runs");
        const size = rows[0][0].to!size_t;
        enforce(size > previous, "Expected one average per size in increasing order");
        previous = size;

        size_t best;
        foreach (j, row; rows)
        {
            const rate = row[1].to!double;
            enforce(rate.isFinite && rate > 0, "Invalid throughput");
            if (rate > rows[best][1].to!double) best = j;
        }
        write(size, " ", rows[best][1]);
        foreach (row; rows)
            write(" ", row[1]);
        writeln();
    }
}
