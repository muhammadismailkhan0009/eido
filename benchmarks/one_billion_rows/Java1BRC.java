import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;
import java.util.concurrent.*;

/**
 * Comparison implementation, not an upstream 1BRC leaderboard submission.
 * Same buffered byte parser, bounded open addressing, four partitions,
 * integer-tenths aggregation and unsigned UTF-8 output order as Eido.
 * No per-row allocation, no memory mapping or external libraries.
 */
public final class Java1BRC {
    private static final int CAPACITY = 32768, MASK = CAPACITY - 1, NAME_BYTES = 100;
    static final class Table {
        final byte[] names = new byte[CAPACITY * NAME_BYTES];
        final long[] stats = new long[CAPACITY * 5];

        static int hash(byte[] name, int offset, int length) {
            int hash = 0;
            for (int i = 0; i < length; i++)
                hash = (hash * 31 + (name[offset+i] & 255)) & MASK;
            return hash;
        }
        void add(byte[] name, int offset, int length, int hash, long count,
                 long total, long low, long high) {
            int slot = hash;
            for (int probes = 0; probes < CAPACITY; probes++, slot = (slot+1)&MASK) {
                int base = slot*5, start = slot*NAME_BYTES;
                long storedLength = stats[base];
                if (storedLength == 0) {
                    System.arraycopy(name, offset, names, start, length);
                    stats[base] = length;
                    stats[base+1] = count; stats[base+2] = total;
                    stats[base+3] = low; stats[base+4] = high;
                    return;
                }
                if (storedLength == length && Arrays.equals(names,start,start+length,name,offset,offset+length)) {
                    stats[base+1] += count; stats[base+2] += total;
                    stats[base+3] = Math.min(stats[base+3],low);
                    stats[base+4] = Math.max(stats[base+4],high);
                    return;
                }
            }
            throw new IllegalArgumentException("station table full");
        }
        void merge(Table other) {
            for (int slot = 0; slot < CAPACITY; slot++) {
                int base = slot*5, length = (int)other.stats[base], start = slot*NAME_BYTES;
                if (length != 0) add(other.names,start,length,hash(other.names,start,length),
                    other.stats[base+1],other.stats[base+2],other.stats[base+3],other.stats[base+4]);
            }
        }
        void write(Path path) throws IOException {
            List<Integer> occupied = new ArrayList<>();
            for (int slot = 0; slot < CAPACITY; slot++) if (stats[slot*5] != 0) occupied.add(slot);
            occupied.sort((a,b) -> Arrays.compareUnsigned(names,a*NAME_BYTES,a*NAME_BYTES+(int)stats[a*5],
                names,b*NAME_BYTES,b*NAME_BYTES+(int)stats[b*5]));
            try (var out = new BufferedWriter(Files.newBufferedWriter(path,StandardCharsets.UTF_8,
                    StandardOpenOption.CREATE_NEW, StandardOpenOption.WRITE))) {
                out.write("{");
                boolean first = true;
                for (int slot : occupied) {
                    if (!first) out.write(", ");
                    first = false;
                    int base = slot*5;
                    out.write(new String(names,slot*NAME_BYTES,(int)stats[base],StandardCharsets.UTF_8));
                    out.write("=");
                    long mean = Math.floorDiv(2*stats[base+2]+stats[base+1],2*stats[base+1]);
                    out.write(tenths(stats[base+3]) + "/" + tenths(mean) + "/" + tenths(stats[base+4]));
                }
                out.write("}\n");
            }
        }
    }
    static String tenths(long n) {
        long a = Math.abs(n);
        return (n < 0 ? "-" : "") + a/10 + "." + a%10;
    }
    static Table scan(Path path, long start, long end) throws IOException {
        var table = new Table();
        if (start >= end) return table;
        long pos = start == 0 ? 0 : start-1;
        boolean skipping = start > 0;
        byte[] buffer = new byte[65536], name = new byte[NAME_BYTES];
        int length = 0, hash = 0, value = 0, whole = 0, fraction = 0;
        boolean number = false, negative = false, dot = false;
        try (var file = new RandomAccessFile(path.toFile(),"r")) {
            file.seek(pos);
            for (int n; (n=file.read(buffer)) != -1;) {
                for (int i=0; i<n; i++,pos++) {
                    if (!skipping && length==0 && !number && n-i>=107) {
                        if (pos>=end) return table;
                        int rowStart=i, rowHash=0, ch=buffer[i]&255;
                        while (ch!=59) {
                            if (ch==10 || i-rowStart>=NAME_BYTES) throw new IllegalArgumentException("invalid name");
                            rowHash=(rowHash*31+ch)&MASK;
                            ch=buffer[++i]&255;
                        }
                        int rowLength=i-rowStart;
                        if (rowLength==0) throw new IllegalArgumentException("empty name");
                        ch=buffer[++i]&255;
                        int sign=1;
                        if (ch==45) { sign=-1; ch=buffer[++i]&255; }
                        if (ch<48 || ch>57) throw new IllegalArgumentException("invalid digit");
                        int measure=ch-48;
                        ch=buffer[++i]&255;
                        if (ch>=48 && ch<=57) {
                            measure=measure*10+ch-48;
                            ch=buffer[++i]&255;
                        }
                        if (ch!=46) throw new IllegalArgumentException("invalid decimal");
                        ch=buffer[++i]&255;
                        if (ch<48 || ch>57 || buffer[i+1]!=10) throw new IllegalArgumentException("invalid fraction");
                        measure=(measure*10+ch-48)*sign;
                        i++; // index of LF; for-loop increment advances past it
                        table.add(buffer,rowStart,rowLength,rowHash,1,measure,measure,measure);
                        pos+=i-rowStart;
                        continue;
                    }
                    int ch = buffer[i] & 255;
                    if (skipping) { if (ch==10) skipping=false; continue; }
                    if (length==0 && !number && pos>=end) return table;
                    if (ch==10) {
                        if (!number || !dot || fraction!=1 || whole==0) throw new IllegalArgumentException("invalid row");
                        long t = negative ? -value : value;
                        table.add(name,0,length,hash,1,t,t,t);
                        length=hash=value=whole=fraction=0; number=negative=dot=false;
                    } else if (!number) {
                        if (ch==59) {
                            if (length==0) throw new IllegalArgumentException("empty name");
                            number=true;
                        } else {
                            if (length==NAME_BYTES) throw new IllegalArgumentException("name too long");
                            name[length++]=(byte)ch; hash=(hash*31+ch)&MASK;
                        }
                    } else if (ch==45 && whole==0 && !negative && !dot) negative=true;
                    else if (ch==46 && !dot && whole>0) dot=true;
                    else {
                        if (ch<48 || ch>57) throw new IllegalArgumentException("invalid digit");
                        if (dot) { if (++fraction>1) throw new IllegalArgumentException("fraction too long"); }
                        else if (++whole>2) throw new IllegalArgumentException("whole too long");
                        value=value*10+ch-48;
                    }
                }
                if (!skipping && length==0 && !number && pos>=end) return table;
            }
        }
        if (pos<end) throw new EOFException("short input");
        if (!skipping && (length!=0 || number)) {
            if (!number || !dot || fraction!=1 || whole==0) throw new IllegalArgumentException("invalid row");
            long t=negative ? -value : value;
            table.add(name,0,length,hash,1,t,t,t);
        }
        return table;
    }
    public static void main(String[] args) throws Exception {
        if (args.length!=3) throw new IllegalArgumentException("mode input output");
        Path input=Path.of(args[1]), output=Path.of(args[2]);
        long size=Files.size(input);
        Table result;
        if ("sequential".equals(args[0])) result=scan(input,0,size);
        else if ("parallel".equals(args[0])) {
            long[] cuts={0,size/4,size/2,size-size/4,size};
            try (var pool=Executors.newFixedThreadPool(4)) {
                List<Future<Table>> work=new ArrayList<>();
                for (int i=0;i<4;i++) {
                    final long start=cuts[i],end=cuts[i+1];
                    work.add(pool.submit(() -> scan(input,start,end)));
                }
                result=work.get(0).get();
                for (int i=1;i<4;i++) result.merge(work.get(i).get());
            }
        } else throw new IllegalArgumentException("invalid mode");
        result.write(output);
        System.out.println(0);
    }
}
