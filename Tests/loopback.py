"""Run the app's Swift session against a local, scripted ELM327 on macOS."""
import pathlib
import socket
import subprocess
import sys
import time

answers = {
    'ATZ': 'ELM327 v1.5', 'ATI': 'ATI\rELM327 v1.5',
    '0120': '7E8 06 41 20 20 00 00 01 00',
    '0140': '7E8 06 41 40 40 00 00 00 00',
    '0101': '7E8 06 41 01 84 00 00 00 00',
    '010C': '7E9 04 41 0C FF FF 00 00 00\r7E8 04 41 0C 1A F8 00 00 00',
    '010D': 'NO DATA', '0105': '7E8 03 41 05 82 00 00 00 00',
    '0123': '7E8 04 41 23 03 E8 00 00 00',
    '03': '7E8 10 0A 43 04 01 71 02 99\r7E8 21 03 00 04 20 00 00 00',
    '07': '7E8 02 47 00 00 00 00 00 00', '0A': 'NO DATA',
}
for option in 'ATE0 ATL0 ATS1 ATH1 ATSP6 ATCAF1 ATCFC1 ATAT1 ATSH7E0 ATSH7DF'.split():
    answers[option] = 'OK'

def simulate(conn):
    buf = b''
    target = ''
    rails = 0
    conn.settimeout(12)
    while True:
        chunk = conn.recv(512)
        if not chunk:
            return
        buf += chunk
        while b'\r' in buf:
            cmd,buf = buf.split(b'\r',1)
            cmd = cmd.decode('ascii')
            if cmd.startswith('ATSH'):
                target = cmd[4:]
            if cmd == '0100':
                reply = 'NO DATA' if target == '7E0' else 'SEARCHING...\r7E8 06 41 00 88 18 00 01 00'
            else:
                reply = answers[cmd]
            if cmd == '0123':
                rails += 1
                if rails >= 4:
                    return
            conn.sendall(reply[:4].encode('ascii'))
            time.sleep(0.008)
            conn.sendall((reply[4:]+'\r\r>').encode('ascii'))

if __name__ == '__main__':
    with socket.socket() as listener:
        listener.bind(('127.0.0.1',0))
        listener.listen()
        listener.settimeout(15)
        with subprocess.Popen([str(pathlib.Path(sys.argv[1]).resolve()),str(listener.getsockname()[1])]) as client:
            try:
                with listener.accept()[0] as link:
                    simulate(link)
                sys.exit(client.wait(timeout=15))
            finally:
                if client.poll() is None:
                    client.terminate()
