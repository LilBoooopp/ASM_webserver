.intel_syntax noprefix
.global _start

.equ SYS_read,		0
.equ SYS_write,		1
.equ SYS_open,		2
.equ SYS_close,		3
.equ SYS_socket,	41
.equ SYS_connect,	42
.equ SYS_accept,	43
.equ SYS_bind,		49
.equ SYS_listen,	50
.equ SYS_fork,		57
.equ SYS_exit,		60

.equ AF_INET,		2
.equ SOCK_STREAM,	1
.equ SOL_SOCKET,	1
.equ SO_REUSEADDR,	2

.equ O_RDONLY,		0

.section .rodata
http_200:
	.ascii "HTTP/1.0 200 OK\r\n\r\n"
http_200_end:
	.equ HTTP_200_LEN, http_200_end - http_200 # = 19

http_404:
	.ascii "HTTP/1.0 404 Not Found\r\n\r\n"
http_404_end:
	.equ HTTP_404_LEN, http_404_end - http_404

default_index:
	.ascii "index.html\0"

.section .text
_start:
	# socket(AF_INET, SOCK_STREAM, 0)
	mov	rax, SYS_socket
	mov	rdi, AF_INET
	mov	rsi, SOCK_STREAM
	xor	rdx, rdx
	syscall
	mov	r12, rax

	# Build sockaddr_in (16 bytes) on the stack
	# layout: [0..1]=family, [2..3]=port(be), [4..7]=addr(be), [8..15]=zero
	sub	rsp, 16
	xor	rax, rax

	mov	word ptr [rsp+0], AF_INET

	mov	ax, 80		# host-order 0x5
	xchg	al, ah		# host-byte -> network byte
	mov	word ptr [rsp+2], ax

	mov	dword ptr [rsp+4], 0	# INADDR_ANY = 0 (htonl(0) == 0)
	mov	qword ptr [rsp+8], 0	# zero padding

	# bind(fd, &sockaddr, 16)	
	mov	rax, SYS_bind
	mov	rdi, r12
	mov	rsi, rsp
	mov	rdx, 16
	syscall

	# listen(fd, backlog)
	mov	rax, SYS_listen
	mov	rdi, r12
	mov	rsi, 0
	syscall

	mov	rbp, rsp

.accept_loop:
	# accept(fd, &client_addr, &addrlen)
	mov	rax, SYS_accept
	mov	rdi, r12
	xor	rsi, rsi
	xor	rdx, rdx
	syscall
	mov	r13, rax		# r13 = client fd

	# fork()
	mov	rax, SYS_fork
	syscall
	test	rax, rax
	jnz	.parent_after_fork

	
	#CHILD: close listening socket fd=3 first (expected)
	mov	rax, SYS_close
	mov	rdi, r12
	syscall

	# make a temporary 4096-byte buffer on the stack
	sub	rsp, 4096 + 256
	mov	r15, rsp	# r15 = path_buf (topmost 256)
	add	r15, 4096	# path_buf at higher address
	mov	r14, rsp	# r14 = req_buf
	

	# read(client_fd, buf, count)
	mov	rax, SYS_read
	mov	rdi, r13
	mov	rsi, r14
	mov	rdx, 4096
	syscall

	# PARSING
	# Assume request starts with "GET " and a space after method
	# start = req_buf + 4
	lea	rbx, [r14 + 4]	# rbx = start of path (after "GET ")
	xor	rcx, rcx	# rcx = count

.copy_loop:
	cmp	rcx, 511
	jae	.path_done
	mov	al, byte ptr [rbx]
	cmp	al, 0x20	# space
	je	.path_done
	cmp	al, 0x0d	# '\r'
	je	.path_done
	cmp	al, 0x0a	# '\n'
	je	.path_done
	cmp	al, '?'		# stop at query
	je	.path_done
	test	al, al
	je	.path_done
	mov	byte ptr [r15 + rcx], al
	inc	rbx
	inc	rcx
	jmp	.copy_loop

.path_done:
	mov	byte ptr [r15 + rcx], 0	# NUL-terminate

	# open(path, O_RDONLY)
	mov	rax, SYS_open
	mov	rdi, r15
	mov	rsi, O_RDONLY
	xor	rdx, rdx
	syscall
	mov	r8, rax
	js	.child_send_header_only

	# read(file, req_buf, 4096) (reuse req buffer)
	mov	rax, SYS_read
	mov	rdi, r8
	mov	rsi, r14
	mov	rdx, 4096
	syscall
	mov	r9, rax

	#close(file)
	mov	rax, SYS_close
	mov	rdi, r8
	syscall

.child_send_header:	
	# SEND 200 HEADER, THEN BODY
	# write(client_fd, "HTTP/1.0 200\r\n\r\n", 19)
	mov	rax, SYS_write
	mov	rdi, r13
	lea	rsi, [rip + http_200]
	mov	rdx, HTTP_200_LEN
	syscall

	# write (client, req_buf, n)
	mov	rax, SYS_write
	mov	rdi, r13	# client
	mov	rsi, r14	# buf
	mov	rdx, r9
	syscall
	jmp	.child_close_and_exit

.child_send_header_only:
	xor	r9, r9
	jmp	.child_send_header

.child_close_and_exit:
	mov	rax, SYS_close
	mov	rdi, r13
	syscall
	mov	rax, SYS_exit
	xor	rdi, rdi
	syscall


.parent_after_fork:
	# close(fd)
	mov	rax, SYS_close
	mov	rdi, r13
	syscall

	mov	rsp, rbp
	jmp	.accept_loop
