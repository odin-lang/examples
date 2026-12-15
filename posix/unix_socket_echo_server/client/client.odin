package main

import "core:fmt"
import "core:os"
import "core:sys/posix"

unix_echo_client :: proc(path: string) {
	sock := posix.socket(.UNIX, .STREAM, .IP)
	if sock < 0 {
		fmt.printfln("Failed to create a socket: %s", posix.strerror(posix.get_errno()))
		return
	}

	addr := posix.sockaddr_un {
		sun_family = .UNIX,
	}
	copy(addr.sun_path[:], path)
	addr.sun_path[len(path)] = 0

	if posix.connect(sock, (^posix.sockaddr)(&addr), size_of(addr)) != .OK {
		fmt.printfln("Failed to connect: %s", posix.strerror(posix.get_errno()))
		return
	}

	buffer: [256]u8
	for {
		n, err_read := os.read(os.stdin, buffer[:])
		if err_read != nil {
			fmt.println("Failed to read data")
			break
		}
		if n == 0 || (n == 1 && buffer[0] == '\n') {
			break
		}
		data := buffer[:n]

		sent := posix.send(sock, rawptr(raw_data(data)), len(data), {})
		if sent < 0 {
			fmt.printfln("Failed to send data: %s", posix.strerror(posix.get_errno()))
			return
		}

		fmt.printfln("Client sent [ %d bytes ]: %s", sent, data[:sent])

		data_len := posix.recv(sock, &buffer, len(buffer), {})
		switch {
		case data_len < 0:
			fmt.printfln("Failed to receive data: %s", posix.strerror(posix.get_errno()))
		case data_len == 0:
			fmt.println("Server closed connection")
		case true:
			fmt.printfln("Client received [ %d bytes ]: %s", data_len, buffer[:data_len])
		}
	}

	posix.close(sock)
}

main :: proc() {
	unix_echo_client("./mysocket")
}
