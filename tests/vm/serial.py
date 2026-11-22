# serial.py SOCK "command" [timeout]: run as root on the VM's serial console (gui.sh), print the output
import socket, sys, time, uuid
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.settimeout(0.5)
m = uuid.uuid4().hex[:8]
s.sendall(f"stty -echo cols 250 2>/dev/null; printf 'B%s\\n' {m}; {sys.argv[2]}; printf 'E%s\\n' {m}\n".encode())
buf = b""; end = time.time() + float(sys.argv[3] if len(sys.argv) > 3 else 60)
while time.time() < end and f"E{m}\r\n".encode() not in buf and f"E{m}\n".encode() not in buf:
    try: buf += s.recv(65536)
    except socket.timeout: pass
t = buf.decode(errors="replace").replace("\r", "")
i = t.rfind(f"B{m}\n"); j = t.rfind(f"E{m}")
print(t[i + len(m) + 2: j] if i >= 0 and j > i else t[-3000:])
