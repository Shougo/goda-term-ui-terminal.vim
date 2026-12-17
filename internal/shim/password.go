//go:build linux || darwin

package shim

import (
	"bytes"
	"sync"
	"syscall"
	"time"
	"unsafe"
)

// password tells the editor when the command reads a password: its pseudo
// terminal is in canonical mode with no echo (sudo, ssh, gpg, read -s), as
// libghostty and ghostel see it. The termios of the master are those of
// the terminal of the command (Linux, macOS).
//
// It says "password" "1" when the terminal gets in that mode, and "0" when
// it gets out of it, or the keys of a line (a new line) are typed: the
// password was given. It says "1" again after the command wrote something
// (a new prompt: "Sorry, try again."), not after a new line alone.
type password struct {
	mu sync.Mutex
	// said: "1" was said, and not "0" since. armed: it may be said (the
	// command wrote text since the last line typed).
	said, armed bool
	// pending is what typed() says, at the next check.
	pending string
	// last is when the output was written last: what is said goes between
	// two writes, not in an escape sequence that one of them ends in.
	last time.Time
}

// reading reports whether the terminal fd is in the mode of a password.
func reading(fd uintptr) bool {
	var t syscall.Termios
	if err := ioctl(fd, getTermios, uintptr(unsafe.Pointer(&t))); err != nil {
		return false
	}
	return t.Lflag&syscall.ICANON != 0 && t.Lflag&syscall.ECHO == 0
}

// check is what to say ("1", "0" or "") with the terminal reading a
// password or not (on).
func (p *password) check(on bool) string {
	p.mu.Lock()
	defer p.mu.Unlock()
	if s := p.pending; s != "" {
		p.pending = ""
		return s
	}
	switch {
	case on && !p.said && p.armed:
		p.said = true
		return "1"
	case !on && p.said:
		p.said, p.armed = false, true
		return "0"
	case !on:
		p.armed = true
	}
	return ""
}

// typed is called after the keys b are typed.
func (p *password) typed(b []byte) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if bytes.ContainsAny(b, "\r\n") {
		p.armed = false
		if p.said {
			p.said, p.pending = false, "0"
		}
	}
}

// wrote is called after the output b was written.
func (p *password) wrote(b []byte) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.last = time.Now()
	if !p.said && bytes.ContainsFunc(b, func(r rune) bool { return r > ' ' && r != 0x7f }) {
		p.armed = true
	}
}

// idle reports whether no output was written for d.
func (p *password) idle(d time.Duration) bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return time.Since(p.last) >= d
}
