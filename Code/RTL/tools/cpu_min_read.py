"""Is the CPU running under src/cpu_min.v?  Two `capture` reads over the serial console.
Needs the normal firmware.  usage: cpu_min_read.py [COM49] [gap seconds, default 2.5]"""
import serial, sys, time

port = sys.argv[1] if len(sys.argv) > 1 else 'COM49'
gap = float(sys.argv[2]) if len(sys.argv) > 2 else 2.5
s = serial.Serial()
s.port = port
s.baudrate = 115200
s.dtr = False       # DTR or RTS on would reset the ESP32
s.rts = False
s.timeout = 0.2
s.open()


def read():
    s.reset_input_buffer()
    s.write(b'frame\r\n')
    end = time.time() + 3
    k = 0
    while time.time() < end:
        l = s.readline().decode('utf-8', 'replace')
        if 'RX_FRAME' in l:
            k += 1
            if k == 4:      # the frame's bytes 48-63
                b = [int(x, 16) for x in l.split('RX_FRAME:')[1].split()]
                return b if b[12] == 0x5A else None
    return None


a = read()
time.sleep(gap)
b = read()
s.close()
if not a or not b:
    sys.exit('NO-FRAME: cpu_min not loaded, or the normal firmware is not running')
addr = lambda f: f[1] << 8 | f[0]
resets = (b[3] - a[3]) & 255
vectors = (b[4] - a[4]) & 255
sync = b[5] | b[6] << 8 | b[7] << 16
pins = b[2]
frozen = resets > 0 and vectors == 0 and addr(a) == addr(b)
print(f'{"FROZEN " if frozen else "running"} addr ${addr(a):04X}->${addr(b):04X} '
      f'resets +{resets} vectors +{vectors} sync {sync} | '
      f'irqb={pins >> 5 & 1} rdy={pins >> 4 & 1} nmib={pins >> 3 & 1} be={pins >> 2 & 1} | low-seen {b[13] >> 4:04b}')
