"""download_disk_file.py <path_on_sd> <local_path> [port] [baud]"""
import sys
import time

import q2e_transfer

if len(sys.argv) < 3:
    sys.exit(__doc__)
src, dest = sys.argv[1:3]
port = sys.argv[3] if len(sys.argv) > 3 else "COM49"
baud = int(sys.argv[4]) if len(sys.argv) > 4 else 1000000

s = q2e_transfer.open_port(port)
t0 = time.time()
show = lambda n: print(f"  {n} bytes", end="\r")
try:
    data, resent = q2e_transfer.get(s, src, baud, show)
except IOError as e:
    sys.exit(f"\nDownload of {src} FAILED: {e}")
with open(dest, "wb") as f:
    f.write(data)
print(f"\nDownload of {src} SUCCESSFUL in {time.time() - t0:.1f} s, {resent} packets asked for again")
