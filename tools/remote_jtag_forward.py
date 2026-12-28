# Optional fallback helper for the PC that physically holds the USB JTAG cable.
# Plain user mode, no administrator rights required.
#
# Background:
#   Some FPGA vendor programmer applications support a "virtual cable" /
#   remote JTAG server mode. The vendor's JTAG server process may bind only to
#   the loopback interface (127.0.0.1) instead of all interfaces, which makes
#   it unreachable from another machine on the LAN.
#   This helper is a minimal TCP forwarder: it listens on 0.0.0.0:<listen_port>
#   on the cable-side PC and pipes every connection to the local JTAG server.
#   The controller-side PC then connects to <listen_port> instead of 36548.
#
# Usage:
#   python remote_jtag_forward.py [listen_port] [target_host] [target_port]
#
#   listen_port : TCP port to listen on        (default 36549)
#   target_host : JTAG server address          (default 127.0.0.1)
#   target_port : JTAG server port             (default 36548)
#
# Example:
#   python remote_jtag_forward.py 36549
import socket
import sys
import threading

LPORT = int(sys.argv[1]) if len(sys.argv) > 1 else 36549
THOST = sys.argv[2] if len(sys.argv) > 2 else "127.0.0.1"
TPORT = int(sys.argv[3]) if len(sys.argv) > 3 else 36548


def pipe(a, b):
    try:
        while True:
            data = a.recv(65536)
            if not data:
                break
            b.sendall(data)
    except OSError:
        pass
    finally:
        for s in (a, b):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("0.0.0.0", LPORT))
srv.listen(8)
print(f"Forward listening on 0.0.0.0:{LPORT} -> {THOST}:{TPORT}")
while True:
    c, addr = srv.accept()
    try:
        u = socket.create_connection((THOST, TPORT), timeout=10)
    except OSError as e:
        print(f"cannot reach local JTAG server: {e}")
        c.close()
        continue
    threading.Thread(target=pipe, args=(c, u), daemon=True).start()
    threading.Thread(target=pipe, args=(u, c), daemon=True).start()
