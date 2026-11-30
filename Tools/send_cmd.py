import sys, time, serial

cmd = sys.argv[1] if len(sys.argv) > 1 else "disks"
port = sys.argv[2] if len(sys.argv) > 2 else "COM49"

s = serial.Serial()
s.port, s.baudrate, s.timeout = port, 115200, 1.0
s.dtr = s.rts = False
s.open()

# Clean buffer
time.sleep(0.1)
s.reset_input_buffer()

print(f">>> Sending command: {cmd}")
s.write(f"{cmd}\n".encode("ascii"))
s.flush()

t0 = time.time()
while time.time() - t0 < 3.0:
    l = s.readline().decode("ascii", errors="ignore").strip()
    if l:
        print(l)

s.close()
