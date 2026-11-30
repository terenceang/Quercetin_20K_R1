"""upload_disk_file.py <local_path> <dest_path_on_sd> [port] [baud]"""
import sys
import time

import q2e_transfer

if len(sys.argv) < 3:
    sys.exit(__doc__)
src, dest = sys.argv[1:3]
port = sys.argv[3] if len(sys.argv) > 3 else "COM49"
baud = int(sys.argv[4]) if len(sys.argv) > 4 else 1000000

with open(src, "rb") as f:
    data = f.read()
s = q2e_transfer.open_port(port)
t0 = time.time()
show = lambda n: print(f"  {n}/{len(data)} bytes ({n * 100 // len(data)}%)", end="\r")
try:
    resent = q2e_transfer.put(s, data, dest, baud, show)
except IOError as e:
    sys.exit(f"\nUpload of {dest} FAILED: {e}")
print(f"\nUpload of {dest} SUCCESSFUL in {time.time() - t0:.1f} s, {resent} packets sent again")
