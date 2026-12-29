"""Minimal, strict MQTT 3.1.1 broker for the tests. Writes everything it receives as JSON lines.

usage: broker.py PORT LOGFILE SECONDS [--drop-after N]   (N = close the first connection after N publishes)
"""
import json
import socket
import sys
import time

port, log_path, seconds = int(sys.argv[1]), sys.argv[2], float(sys.argv[3])
drop_after = int(sys.argv[5]) if len(sys.argv) > 5 else 0
end = time.time() + seconds
log = open(log_path, "w", encoding="utf-8")


def note(**entry):
    log.write(json.dumps(entry) + "\n")
    log.flush()


def exact(conn, count):
    data = b""
    while len(data) < count:
        part = conn.recv(count - len(data))
        if not part:
            raise EOFError
        data += part
    return data


def text(data, at):
    size = int.from_bytes(data[at:at + 2], "big")
    assert at + 2 + size <= len(data), "string exceeds packet"
    return data[at + 2:at + 2 + size].decode("utf-8"), at + 2 + size


def serve(conn):
    global drop_after
    will = None
    published = 0
    try:
        while True:
            head = exact(conn, 1)[0]
            length = shift = 0
            while True:
                digit = exact(conn, 1)[0]
                length |= (digit & 127) << shift
                shift += 7
                if not digit & 128:
                    break
            body = exact(conn, length)
            kind = head >> 4
            if kind == 1:
                assert head == 0x10
                name, at = text(body, 0)
                assert (name, body[at]) == ("MQTT", 4)
                flags, keep_alive = body[at + 1], int.from_bytes(body[at + 2:at + 4], "big")
                assert not flags & 1
                client, at = text(body, at + 4)
                will_topic, at = text(body, at)
                will_text, at = text(body, at)
                will = {"topic": will_topic, "payload": will_text, "retain": bool(flags & 0x20)}
                user = password = None
                if flags & 0x80:
                    user, at = text(body, at)
                if flags & 0x40:
                    password, at = text(body, at)
                assert at == len(body), "bytes left over in CONNECT"
                ok = (user, password) == ("tester", "gehe\u00efm")
                note(event="connect", client=client, keep_alive=keep_alive, will=will, ok=ok)
                conn.sendall(bytes([0x20, 2, 0, 0 if ok else 4]))
                if not ok:
                    will = None
                    return
            elif kind == 3:
                assert (head >> 1) & 3 == 1, "QoS 1 expected"
                topic, at = text(body, 0)
                note(event="publish", topic=topic, payload=body[at + 2:].decode("utf-8"), retain=bool(head & 1))
                conn.sendall(bytes([0x40, 2]) + body[at:at + 2])
                published += 1
                if drop_after and published >= drop_after:
                    drop_after = 0
                    return
            elif kind == 12:
                assert head == 0xC0 and length == 0
                note(event="ping")
                conn.sendall(bytes([0xD0, 0]))
            elif kind == 14:
                assert head == 0xE0 and length == 0
                note(event="disconnect")
                will = None
                return
            else:
                raise AssertionError("unexpected packet %#x" % head)
    except AssertionError as problem:
        note(event="protocol-error", text=str(problem))
    except (EOFError, OSError):
        pass
    finally:
        conn.close()
        if will:
            note(event="will", **will)


server = socket.create_server(("127.0.0.1", port))
server.settimeout(0.5)
while time.time() < end:
    try:
        connection, _ = server.accept()
    except socket.timeout:
        continue
    connection.settimeout(max(1, end - time.time()))
    serve(connection)
