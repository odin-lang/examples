package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:thread"

is_ctrl_d :: proc(bytes: []u8) -> bool {
	return len(bytes) == 1 && bytes[0] == 4
}

is_empty :: proc(bytes: []u8) -> bool {
	return(
		(len(bytes) == 2 && bytes[0] == '\r' && bytes[1] == '\n') ||
		(len(bytes) == 1 && bytes[0] == '\n') \
	)
}

handle_msg :: proc(client: posix.FD) {
	buf: [256]u8

	for {
		bytes_recv := posix.recv(client, &buf, len(buf), {})
		if bytes_recv < 0 {
			fmt.printfln("Failed during recv: %s", posix.strerror(posix.get_errno()))
			break
		}

		received := buf[:bytes_recv]
		if len(received) == 0 || is_ctrl_d(received) || is_empty(received) {
			fmt.println("Disconnecting client")
			break
		}


		fmt.printfln("Server received [ %d bytes ]: %s", len(received), received)

		bytes_sent := posix.send(client, &buf, len(received), {})
		if bytes_sent < 0 {
			fmt.printfln("Failed to send data: %s", posix.strerror(posix.get_errno()))
		}
		sent := buf[:bytes_sent]
		fmt.printfln("Server sent [ %d bytes ]: %s", len(sent), sent)
	}

	posix.close(client)
}

unix_echo_server :: proc(path: string, nconn: int) {
	sock := posix.socket(.UNIX, .STREAM, .IP)
	if sock < 0 {
		fmt.printfln("Failed to create a socket: %s", posix.strerror(posix.get_errno()))
		return
	}

	local := posix.sockaddr_un {
		sun_family = .UNIX,
	}
	copy(local.sun_path[:], path)
	local.sun_path[len(path)] = 0

	if os.exists(path) {
		// remove the previous socket otherwise it will error with
		// "address in use"
		os.remove(path)
	}

	if posix.bind(sock, (^posix.sockaddr)(&local), size_of(local)) != .OK {
		fmt.printfln("Failed to bind: %s", posix.strerror(posix.get_errno()))
		return
	}

	if posix.listen(sock, c.int(nconn)) != .OK {
		fmt.printfln("Failed to start listening: %s", posix.strerror(posix.get_errno()))
	}

	waiting := true

	for waiting {
		fmt.println("Waiting for connections...")

		addr_len: posix.socklen_t
		remote: posix.sockaddr_un
		client := posix.accept(sock, (^posix.sockaddr)(&remote), &addr_len)
		if client < 0 {
			fmt.printfln(
				"Failed to accept a new connection: %s",
				posix.strerror(posix.get_errno()),
			)
		}

		thread.create_and_start_with_poly_data(client, handle_msg)
		fmt.println("One client just connected")
	}
}

main :: proc() {
	unix_echo_server("./mysocket", 5)
}
