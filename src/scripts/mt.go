package main

// mt — микро-тест-лестница для поиска syscall, убивающего amneziawg-go на RTL9607C.
// Печатает STEP перед каждым опасным вызовом и OK после.
// MIPS BE: TUNSETIFF=0x800454ca, TUNGETIFF=0x400454d2 (uapi: _IOR('T',210,unsigned int), НЕ 208!).
import (
	"fmt"
	"os"
	"syscall"
	"unsafe"
)

var out *os.File

func emit(tag, s string) {
	out.WriteString(tag + " " + s + "\n")
	out.Sync()
}

func fail(s string) {
	emit("FAIL", s)
	os.Exit(1)
}

func cstr(b []byte) string {
	for i, c := range b {
		if c == 0 {
			return string(b[:i])
		}
	}
	return string(b)
}

func put32be(b []byte, off int, v uint32) {
	b[off] = byte(v >> 24)
	b[off+1] = byte(v >> 16)
	b[off+2] = byte(v >> 8)
	b[off+3] = byte(v)
}

func put16be(b []byte, off int, v uint16) {
	b[off] = byte(v >> 8)
	b[off+1] = byte(v)
}

type ifreq struct {
	Name  [16]byte
	Flags uint16
	_     [22]byte
}

const (
	TUNSETIFF = 0x800454ca // _IOW('T',202,int) MIPS
	TUNGETIFF = 0x400454d2 // _IOR('T',210,unsigned int) MIPS (0xd0 = 208 — ОШИБКА!)
	IFF_TUN   = 0x0002
	IFF_TAP   = 0x0020
	IFF_NO_PI = 0x1000
	RTM_GETLINK = 18
	RTM_SETLINK = 19
	IFLA_MTU  = 4
)

func main() {
	out = os.Stdout
	emit("PID", fmt.Sprint(os.Getpid()))
	emit("STEP", "runtime-up")

	mode := "tun"
	if len(os.Args) > 1 {
		mode = os.Args[1]
	}
	name := "awgtest"
	devFlags := uint16(IFF_TUN | IFF_NO_PI)
	if mode == "tap" {
		name = "awgtap"
		devFlags = uint16(IFF_TAP | IFF_NO_PI) // IFF_TAP=0x0020: ARPHRD_ETHER вместо ARPHRD_NONE
	}
	emit("MODE", mode+" name="+name)

	// 1. open
	fd, err := syscall.Open("/dev/net/tun", syscall.O_RDWR, 0)
	if err != nil {
		fail("open /dev/net/tun: " + err.Error())
	}
	emit("OK", fmt.Sprintf("open fd=%d", fd))

	// 2. TUNSETIFF
	var ifr ifreq
	copy(ifr.Name[:], name)
	ifr.Flags = devFlags
	emit("STEP", "ioctl TUNSETIFF")
	_, _, e1 := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), TUNSETIFF, uintptr(unsafe.Pointer(&ifr)))
	if e1 != 0 {
		fail(fmt.Sprintf("TUNSETIFF errno=%d", e1))
	}
	emit("OK", fmt.Sprintf("TUNSETIFF name=%q", cstr(ifr.Name[:])))

	// 3. TUNGETIFF
	var ifr2 ifreq
	emit("STEP", "ioctl TUNGETIFF")
	_, _, e2 := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), TUNGETIFF, uintptr(unsafe.Pointer(&ifr2)))
	if e2 != 0 {
		fail(fmt.Sprintf("TUNGETIFF errno=%d", e2))
	}
	emit("OK", fmt.Sprintf("TUNGETIFF name=%q", cstr(ifr2.Name[:])))

	// 4. nonblock
	emit("STEP", "SetNonblock")
	if nberr := syscall.SetNonblock(fd, true); nberr != nil {
		fail("SetNonblock: " + nberr.Error())
	}
	emit("OK", "SetNonblock")

	// 5. socketpair AF_UNIX (используется в tun CreateTUNFromFile)
	emit("STEP", "socketpair AF_UNIX")
	sps, sperr := syscall.Socketpair(syscall.AF_UNIX, syscall.SOCK_STREAM, 0)
	if sperr != nil {
		fail("socketpair: " + sperr.Error())
	}
	emit("OK", fmt.Sprintf("socketpair %v", sps))
	syscall.Close(sps[0])
	syscall.Close(sps[1])

	// 6. netlink: socket + bind
	emit("STEP", "netlink socket")
	nlfd, nlerr := syscall.Socket(syscall.AF_NETLINK, syscall.SOCK_RAW, syscall.NETLINK_ROUTE)
	if nlerr != nil {
		fail("netlink socket: " + nlerr.Error())
	}
	emit("OK", fmt.Sprintf("netlink fd=%d", nlfd))
	emit("STEP", "netlink bind")
	if berr := syscall.Bind(nlfd, &syscall.SockaddrNetlink{}); berr != nil {
		fail("netlink bind: " + berr.Error())
	}
	emit("OK", "netlink bind")

	// 7. RTM_GETLINK dump (как в wg setMTU)
	emit("STEP", "netlink send RTM_GETLINK dump")
	buf := make([]byte, 32) // nlmsghdr(16) + ifinfomsg(16)
	put32be(buf, 0, 32)
	put16be(buf, 4, RTM_GETLINK)
	put16be(buf, 6, 0x301) // NLM_F_REQUEST|NLM_F_ROOT|NLM_F_MATCH
	put32be(buf, 8, 777)
	put32be(buf, 12, 0)
	if serr := syscall.Sendto(nlfd, buf, 0, &syscall.SockaddrNetlink{}); serr != nil {
		fail("netlink sendto: " + serr.Error())
	}
	emit("OK", "netlink sendto")

	emit("STEP", "netlink recv dump reply")
	rbuf := make([]byte, 16384)
	n, _, rerr := syscall.Recvfrom(nlfd, rbuf, 0)
	if rerr != nil {
		fail("netlink recvfrom: " + rerr.Error())
	}
	emit("OK", fmt.Sprintf("recvfrom n=%d", n))

	// 8. RTM_SETLINK с MTU + ACK (вторая половина setMTU)
	emit("STEP", "netlink RTM_SETLINK mtu=1420 ack")
	if n >= 16 {
		ifIndex := uint32(rbuf[20])<<24 | uint32(rbuf[21])<<16 | uint32(rbuf[22])<<8 | uint32(rbuf[23])
		msg := make([]byte, 40) // hdr(16)+ifinfomsg(16)+rtattr(8)
		put32be(msg, 0, 40)
		put16be(msg, 4, RTM_SETLINK)
		put16be(msg, 6, 0x105) // NLM_F_REQUEST|NLM_F_ACK
		put32be(msg, 8, 778)
		put32be(msg, 12, 0)
		// ifinfomsg: family, pad, type, index, flags, change
		msg[17] = 0
		put16be(msg, 18, 0)
		put32be(msg, 20, ifIndex)
		put32be(msg, 24, 0)
		put32be(msg, 28, 0)
		// rtattr IFLA_MTU
		put16be(msg, 32, 8)
		put16be(msg, 34, IFLA_MTU)
		put32be(msg, 36, 1420)
		if serr := syscall.Sendto(nlfd, msg, 0, &syscall.SockaddrNetlink{}); serr != nil {
			fail("netlink setlink sendto: " + serr.Error())
		}
		abuf := make([]byte, 512)
		an, _, aerr := syscall.Recvfrom(nlfd, abuf, 0)
		if aerr != nil {
			fail("netlink setlink recv: " + aerr.Error())
		}
		emit("OK", fmt.Sprintf("setlink ack n=%d idx=%d", an, ifIndex))
	} else {
		emit("SKIP", "no dump reply, setlink skipped")
	}
	syscall.Close(nlfd)

	// 9. epoll
	emit("STEP", "epoll_create1")
	epfd, eerr := syscall.EpollCreate1(0)
	if eerr != nil {
		fail("epoll_create1: " + eerr.Error())
	}
	emit("OK", fmt.Sprintf("epoll fd=%d", epfd))
	emit("STEP", "epoll_ctl ADD tunfd")
	ev := syscall.EpollEvent{Events: syscall.EPOLLIN, Fd: int32(fd)}
	if cerr := syscall.EpollCtl(epfd, syscall.EPOLL_CTL_ADD, fd, &ev); cerr != nil {
		fail("epoll_ctl: " + cerr.Error())
	}
	emit("OK", "epoll_ctl")
	emit("STEP", "epoll_wait 100ms")
	events := make([]syscall.EpollEvent, 4)
	en, werr := syscall.EpollWait(epfd, events, 100)
	if werr != nil {
		fail("epoll_wait: " + werr.Error())
	}
	emit("OK", fmt.Sprintf("epoll_wait n=%d", en))
	syscall.Close(epfd)

	// 10. goroutine + sleep (sched)
	emit("STEP", "goroutine+sleep 300ms")
	done := make(chan int)
	go func() { done <- 1 }()
	<-done
	ts := syscall.Timespec{Sec: 0, Nsec: 300000000}
	syscall.Nanosleep(&ts, nil)
	emit("OK", "goroutine+sleep")

	// 11. cleanup: close tun fd (interface awgtest исчезает)
	emit("STEP", "close tun fd")
	syscall.Close(fd)
	emit("DONE", "all-ok")
}
