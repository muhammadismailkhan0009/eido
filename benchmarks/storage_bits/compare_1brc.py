"""Generate an isolated 1BRC variant using Eido bit primitives for name comparison."""
import argparse
from pathlib import Path
import shutil

# Preconditions are enforced by the caller's known ordinary contiguous byte
# descriptors; not a replacement for the general packed/strided equalRange API.
EQUALITY = """        function equalContiguous(Storage<Byte> left, Int leftOffset,
            Storage<Byte> right, Int rightOffset, Int length) returns Bool {
            var a = leftOffset * 8;
            var b = rightOffset * 8;
            var remaining = length * 8;
            while (remaining >= 64) {
                if (Storage<Byte>.memory.readBits(left, a, 64) !=
                    Storage<Byte>.memory.readBits(right, b, 64)) { return false; }
                set a = a + 64;
                set b = b + 64;
                set remaining = remaining - 64;
            }
            if (remaining > 0) {
                return Storage<Byte>.memory.readBits(left, a, remaining) ==
                    Storage<Byte>.memory.readBits(right, b, remaining);
            }
            return true;
        }

"""

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    source = root / "examples/one_billion_rows"
    shutil.copytree(source, args.destination, ignore=shutil.ignore_patterns("__pycache__"))
    target = args.destination / "Stations.eido"
    text = target.read_text()
    old = "Storage<Byte>.memory.equalRange(nameStorage, slot * 100, name, nameOffset, length)"
    assert text.count(old) == 1
    text = text.replace(old, "Stations.kernel.equalContiguous(nameStorage, slot * 100, name, nameOffset, length)")
    text = text.replace("        function aggregateHashed(", EQUALITY+"        function aggregateHashed(")
    target.write_text(text)

if __name__ == "__main__":
    main()
