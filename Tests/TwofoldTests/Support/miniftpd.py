#!/usr/bin/env python3
"""A tiny FTP server for Twofold's tests. Not for real use.

    miniftpd.py <root folder> [--user NAME --password SECRET] [--no-mlsd]

Listens on 127.0.0.1 on a free port, prints "PORT <n>" and serves <root folder>
as "/". It stops when its standard input is closed.
"""
import argparse
import os
import shutil
import socket
import sys
import threading
import time


class Session(threading.Thread):
    def __init__(self, conn, options):
        super().__init__(daemon=True)
        self.conn = conn
        self.file = conn.makefile("rb")
        self.options = options
        self.cwd = "/"
        self.user = None
        self.authed = False
        self.passive = None
        self.rename_from = None

    # -- helpers -----------------------------------------------------------

    def reply(self, text):
        self.conn.sendall((text + "\r\n").encode("utf-8"))

    def virtual(self, arg):
        path = arg if arg.startswith("/") else os.path.join(self.cwd, arg)
        parts = []
        for part in path.split("/"):
            if part in ("", "."):
                continue
            if part == "..":
                if parts:
                    parts.pop()
                continue
            parts.append(part)
        return "/" + "/".join(parts)

    def real(self, arg):
        return os.path.join(self.options.root, self.virtual(arg).lstrip("/"))

    def open_data(self):
        listener = self.passive
        self.passive = None
        if listener is None:
            return None
        listener.settimeout(10)
        data, _ = listener.accept()
        listener.close()
        return data

    def send_data(self, payload):
        self.reply("150 Opening data connection")
        data = self.open_data()
        if data is None:
            self.reply("425 Use PASV or EPSV first")
            return
        data.sendall(payload)
        data.close()
        self.reply("226 Transfer complete")

    def listing_line(self, folder, name):
        info = os.lstat(os.path.join(folder, name))
        is_link = os.path.islink(os.path.join(folder, name))
        is_dir = os.path.isdir(os.path.join(folder, name)) and not is_link
        kind = "l" if is_link else ("d" if is_dir else "-")
        stamp = time.strftime("%b %d %H:%M", time.localtime(info.st_mtime))
        shown = name
        if is_link:
            shown += " -> " + os.readlink(os.path.join(folder, name))
        bits = "".join(letter if info.st_mode & flag else "-" for letter, flag in zip("rwxrwxrwx", [256, 128, 64, 32, 16, 8, 4, 2, 1]))
        return "%s%s   1 owner    group    %12d %s %s" % (kind, bits, info.st_size, stamp, shown)

    def mlsd_line(self, folder, name):
        full = os.path.join(folder, name)
        info = os.lstat(full)
        if os.path.islink(full):
            kind = "OS.unix=symlink"
        elif os.path.isdir(full):
            kind = "dir"
        else:
            kind = "file"
        stamp = time.strftime("%Y%m%d%H%M%S", time.gmtime(info.st_mtime))
        return "type=%s;size=%d;modify=%s;unix.mode=%04o;unix.owner=owner;unix.group=group; %s" % (
            kind, info.st_size, stamp, info.st_mode & 0o7777, name)

    # -- main loop ---------------------------------------------------------

    def run(self):
        try:
            self.reply("220 miniftpd ready")
            while True:
                raw = self.file.readline()
                if not raw:
                    break
                line = raw.decode("utf-8").rstrip("\r\n")
                command, _, arg = line.partition(" ")
                command = command.upper()
                if command == "QUIT":
                    self.reply("221 Bye")
                    break
                if not self.handle(command, arg):
                    break
        except (OSError, UnicodeDecodeError):
            pass
        finally:
            try:
                self.conn.close()
            except OSError:
                pass

    def handle(self, command, arg):
        options = self.options
        if command == "USER":
            self.user = arg
            self.reply("331 Password required")
            return True
        if command == "PASS":
            ok = options.user is None or (self.user == options.user and arg == options.password)
            self.authed = ok
            self.reply("230 Logged in" if ok else "530 Login incorrect")
            return True
        if command in ("SYST", "FEAT", "NOOP", "OPTS"):
            if command == "SYST":
                self.reply("215 UNIX Type: L8")
            elif command == "FEAT":
                features = ["211-Features:", " UTF8", " SIZE", " MDTM"]
                if not options.no_mlsd:
                    features.append(" MLSD")
                for item in features:
                    self.reply(item)
                self.reply("211 End")
            else:
                self.reply("200 OK")
            return True
        if not self.authed:
            self.reply("530 Please log in")
            return True

        if command == "PWD":
            self.reply('257 "%s" is the current directory' % self.cwd)
        elif command in ("CWD", "CDUP"):
            target = self.virtual(".." if command == "CDUP" else arg)
            if os.path.isdir(self.real(target)):
                self.cwd = target
                self.reply("250 Directory changed")
            else:
                self.reply("550 No such directory")
        elif command == "TYPE":
            self.reply("200 Type set")
        elif command in ("PASV", "EPSV"):
            if self.passive is not None:
                self.passive.close()
            listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            listener.bind(("127.0.0.1", 0))
            listener.listen(1)
            self.passive = listener
            port = listener.getsockname()[1]
            if command == "EPSV":
                self.reply("229 Entering Extended Passive Mode (|||%d|)" % port)
            else:
                self.reply("227 Entering Passive Mode (127,0,0,1,%d,%d)" % (port >> 8, port & 255))
        elif command in ("LIST", "NLST", "MLSD"):
            if command == "MLSD" and options.no_mlsd:
                self.reply("500 Unknown command")
                return True
            words = [word for word in arg.split(" ") if word and not word.startswith("-")]
            folder = self.real(" ".join(words)) if words else self.real(self.cwd)
            show_hidden = command == "MLSD" or "-a" in arg.split(" ")
            if not os.path.isdir(folder):
                self.reply("550 No such directory")
                return True
            names = sorted(os.listdir(folder))
            if not show_hidden:
                names = [name for name in names if not name.startswith(".")]
            if command == "NLST":
                lines = names
            elif command == "MLSD":
                lines = [self.mlsd_line(folder, name) for name in names]
            else:
                lines = [self.listing_line(folder, name) for name in names]
            self.send_data(("\r\n".join(lines) + ("\r\n" if lines else "")).encode("utf-8"))
        elif command == "SIZE":
            path = self.real(arg)
            if os.path.isfile(path):
                self.reply("213 %d" % os.path.getsize(path))
            else:
                self.reply("550 Not a plain file")
        elif command == "MDTM":
            path = self.real(arg)
            if os.path.exists(path):
                self.reply("213 " + time.strftime("%Y%m%d%H%M%S", time.gmtime(os.path.getmtime(path))))
            else:
                self.reply("550 No such file")
        elif command == "REST":
            self.reply("350 Restarting at %s" % arg)
        elif command == "RETR":
            path = self.real(arg)
            if not os.path.isfile(path):
                self.reply("550 No such file")
                return True
            with open(path, "rb") as handle:
                self.send_data(handle.read())
        elif command == "STOR":
            path = self.real(arg)
            if not os.path.isdir(os.path.dirname(path)):
                self.reply("550 No such directory")
                return True
            self.reply("150 Ready for data")
            data = self.open_data()
            if data is None:
                self.reply("425 Use PASV or EPSV first")
                return True
            with open(path, "wb") as handle:
                while True:
                    chunk = data.recv(65536)
                    if not chunk:
                        break
                    handle.write(chunk)
            data.close()
            self.reply("226 Transfer complete")
        elif command == "DELE":
            path = self.real(arg)
            if os.path.islink(path) or os.path.isfile(path):
                os.remove(path)
                self.reply("250 Deleted")
            else:
                self.reply("550 No such file")
        elif command == "MKD":
            path = self.real(arg)
            if os.path.exists(path) or not os.path.isdir(os.path.dirname(path)):
                self.reply("550 Cannot create directory")
            else:
                os.mkdir(path)
                self.reply('257 "%s" created' % self.virtual(arg))
        elif command == "RMD":
            path = self.real(arg)
            try:
                os.rmdir(path)
                self.reply("250 Removed")
            except OSError:
                self.reply("550 Cannot remove directory")
        elif command == "RNFR":
            if os.path.lexists(self.real(arg)):
                self.rename_from = self.real(arg)
                self.reply("350 Ready for RNTO")
            else:
                self.reply("550 No such file")
        elif command == "RNTO":
            if self.rename_from is None:
                self.reply("503 RNFR first")
            else:
                shutil.move(self.rename_from, self.real(arg))
                self.rename_from = None
                self.reply("250 Renamed")
        elif command == "SITE":
            words = arg.split(" ", 2)
            if len(words) == 3 and words[0].upper() == "CHMOD":
                try:
                    os.chmod(self.real(words[2]), int(words[1], 8))
                    self.reply("200 SITE CHMOD command successful")
                except (OSError, ValueError):
                    self.reply("550 Could not change permissions")
            else:
                self.reply("502 SITE command not implemented")
        else:
            self.reply("502 Command not implemented")
        return True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("root")
    parser.add_argument("--user")
    parser.add_argument("--password", default="")
    parser.add_argument("--no-mlsd", action="store_true")
    options = parser.parse_args()
    options.root = os.path.realpath(options.root)

    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("127.0.0.1", 0))
    server.listen(16)
    print("PORT %d" % server.getsockname()[1], flush=True)

    def accept_loop():
        while True:
            try:
                conn, _ = server.accept()
            except OSError:
                return
            Session(conn, options).start()

    threading.Thread(target=accept_loop, daemon=True).start()
    # Stop when the test that started us goes away.
    sys.stdin.read()


if __name__ == "__main__":
    main()
