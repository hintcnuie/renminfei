import os, sys, time
sys.path.insert(0, "/tmp"); import mp_serial
HERE = "/Users/think/Doubao/chats/2026-12-13/new-chat/C++创作中国人民飞/AlphaPi移植/备份"
fd = mp_serial.open_port(); time.sleep(0.5); mp_serial.drain(fd, 0.5)
mp_serial.repl(fd, "\x03", 0.6)
data = open(HERE + "/原始课程-main.py", "rb").read()
print("push", len(data), "bytes")
print(mp_serial.put_file(fd, "main.py", data).strip())
mp_serial.repl(fd, "import machine; machine.reset()", 1.0)
time.sleep(2.0)
print(mp_serial.drain(fd, 1.5))
os.close(fd)
