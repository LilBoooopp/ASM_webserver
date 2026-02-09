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

.equ O_RDONLY,		0
.equ O_WRONLY,		1
.equ O_CREAT,		64
.equ MODE_0777,		0777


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
	xor	rsi, rsi
	syscall

	add	rsp, 16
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
	mov	rsp, rbp
	sub	rsp, 8192 + 512 + 8192
	mov	r14, rsp	# r14 = req_buf (8192)
	lea	r15, [rsp + 8192]	# path_buf (512)
	lea	rbx, [r15 + 512]
	

	# read(client_fd, buf, count)
	mov	rax, SYS_read
	mov	rdi, r13
	mov	rsi, r14
	mov	rdx, 8192
	syscall
	mov	r10, rax

	# PARSING
	# if mem[req] starts with "GET " do GET, if "POST " do POST
	# only check first 4/5 bytes
	# check "GET "
	mov	eax, dword ptr [r14]
	cmp	eax, 0x20544547		# "GET "
	je	.do_GET

	# check "POST"
	mov	eax, dword ptr [r14]
	cmp	eax, 0x54534F50		# "POST"
	jne	.send_200_only		# backup just 200 OK
	cmp	byte ptr [r14 + 4], 0x20	# check space after POST
	jne	.send_200_only
	jmp	.do_POST

.parse_path_from_rsi:
	# Ensure absolute path; keep leading '/'
	xor	rcx, rcx
	mov	al, byte ptr [r14 + rsi]
	cmp	al, '/'
	je	.pp_have_slash
	mov	byte ptr [r15 + rcx], '/'
	inc	rcx
	jmp	.pp_copy_loop_start
.pp_have_slash:
	mov	byte ptr [r15 + rcx], '/'
	inc	rcx
	inc	rbx

.pp_copy_loop_start:
.pp_copy_loop:
	cmp	rcx, 511
	jae	.pp_done
	mov	al, byte ptr [r14 + rsi]
	cmp	al, 0x20	# space
	je	.pp_done
	cmp	al, 0x0d	# '\r'
	je	.pp_done
	cmp	al, 0x0a	# '\n'
	je	.pp_done
	cmp	al, '?'		# stop at query
	je	.pp_done
	test	al, al
	je	.pp_done
	mov	byte ptr [r15 + rcx], al
	inc	rsi
	inc	rcx
	jmp	.pp_copy_loop

.pp_done:
	mov	byte ptr [r15 + rcx], 0	# NUL-terminate
	ret

# GET
.do_GET:
	mov	rsi, 4 + 1
	call	.parse_path_from_rsi

	# open(path, O_RDONLY)
	mov	rax, SYS_open
	mov	rdi, r15
	mov	rsi, O_RDONLY
	xor	rdx, rdx
	syscall
	mov	r8, rax
	js	.send_200_then_close_exit

	# read(file, file_buf, 8192)
	mov	rax, SYS_read
	mov	rdi, r8
	mov	rsi, rbx
	mov	rdx, 8192
	syscall
	mov	r9, rax

	# close(file)
	mov	rax, SYS_close
	mov	rdi, r8
	syscall

	# write(4, "HTTP/1.0 200 OK\r\n\r\n", 19)
	mov	rax, SYS_write
	mov	rdi, r13
	lea	rsi, [rip + http_200]
	mov	rdx, HTTP_200_LEN
	syscall

	# write(4, file_buf, nbytes)
	mov	rax, SYS_write
	mov	rdi, r13
	mov	rsi, rbx
	mov	rdx, r9
	syscall
	jmp	.close_client_and_exit

# POST
.do_POST:
	mov	rsi, 5 + 1
	call	.parse_path_from_rsi

	xor	r11, r11

.find_hdr:
	cmp	r11, r10
	jae	.hdr_not_found
	mov	al, byte ptr [r14 + r11]
	cmp	al, 0x0d	# '\r'
	jne	.next_i
	cmp	r11, r10
	jae	.next_i
	mov	al, byte ptr [r14 + r11 + 1]
	cmp	al, 0x0a	# '\n'
	jne	.next_i
	mov	al, byte ptr [r14 + r11 + 2]
	cmp	al, 0x0d
	jne	.next_i
	mov	al, byte ptr [r14 + r11 + 3]
	cmp	al, 0x0a
	jne	.next_i
	jmp	.hdr_found
.next_i:
	inc	r11
	jmp	.find_hdr

.hdr_not_found:
	# no header terminator found
	lea	r8, [r14 + r10]
	xor	r9, r9
	jmp	.open_write_200

.hdr_found:
	lea	r8, [r14 + r11 + 4]
	mov	r9, r10
	sub	r9, r11
	sub	r9, 4

.open_write_200:
	# open(path, O_RDONLY)
	mov	rax, SYS_open
	mov	rdi, r15
	mov	rsi, O_WRONLY | O_CREAT
	mov	rdx, MODE_0777
	syscall
	mov	r10, rax
	# IF open fails keep wrigin 0 bytes

	# write(3, body_ptr, body_len)
	mov	rax, SYS_write
	mov	rdi, r10
	mov	rsi, r8
	mov	rdx, r9
	syscall

	# close(3)
	mov	rax, SYS_close
	mov	rdi, r10
	syscall

	# write (4, "HTTP/1.0 200 OK\r\n\r\n", 19)
	mov	rax, SYS_write
	mov	rdi, r13
	lea	rsi, [rip + http_200]
	mov	rdx, HTTP_200_LEN
	syscall
	jmp	.close_client_and_exit

.send_200_only:
.send_200_then_close_exit:
	mov	rax, SYS_write
	mov	rdi, r13
	lea	rsi, [rip + http_200]
	mov	rdx, HTTP_200_LEN
	syscall
	# fallthrough to close

.close_client_and_exit:
	mov	rax, SYS_close
	mov	rdi, r13
	syscall
	mov	rax, SYS_exit
	xor	rdi, rdi
	syscall

# PARENT
.parent_after_fork:
	mov	rax, SYS_close
	mov	rdi, r13
	syscall
	mov	rsp, rbp
	jmp	.accept_loop

