//go:build linux || darwin

package shim

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"github.com/Shougo/goda-term.vim/kitty"
	"github.com/Shougo/goda-term.vim/pty"
)

// Supported: the shim runs on this system.
func Supported() bool { return true }

func ioctl(fd, req, arg uintptr) error {
	if _, _, e := syscall.Syscall(syscall.SYS_IOCTL, fd, req, arg); e != 0 {
		return e
	}
	return nil
}

type winsize struct{ row, col, x, y uint16 }

func getWinsize(fd uintptr) (winsize, error) {
	var ws winsize
	err := ioctl(fd, syscall.TIOCGWINSZ, uintptr(unsafe.Pointer(&ws)))
	return ws, err
}

func setWinsize(fd uintptr, ws winsize) error {
	return ioctl(fd, syscall.TIOCSWINSZ, uintptr(unsafe.Pointer(&ws)))
}

// makeRaw puts the terminal fd in raw mode (cfmakeraw()): the keys go to
// the command as they are typed, and its output to the terminal as it
// writes it. It returns the mode to restore.
func makeRaw(fd uintptr) (*syscall.Termios, error) {
	var old syscall.Termios
	if err := ioctl(fd, getTermios, uintptr(unsafe.Pointer(&old))); err != nil {
		return nil, err
	}
	t := old
	t.Iflag &^= syscall.IGNBRK | syscall.BRKINT | syscall.PARMRK | syscall.ISTRIP |
		syscall.INLCR | syscall.IGNCR | syscall.ICRNL | syscall.IXON
	t.Oflag &^= syscall.OPOST
	t.Lflag &^= syscall.ECHO | syscall.ECHONL | syscall.ICANON | syscall.ISIG | syscall.IEXTEN
	t.Cflag &^= syscall.CSIZE | syscall.PARENB
	t.Cflag |= syscall.CS8
	t.Cc[syscall.VMIN], t.Cc[syscall.VTIME] = 1, 0
	if err := ioctl(fd, setTermios, uintptr(unsafe.Pointer(&t))); err != nil {
		return nil, err
	}
	return &old, nil
}

// Run runs the command args (its executable found in PATH) in the shim,
// its standard input and output being the terminal of the editor, and is
// its exit code. The editor and the size of a cell come from the
// environment (EnvEditor, EnvCell: without it, no images).
func Run(args []string) int {
	if len(args) == 0 {
		fmt.Fprintln(os.Stderr, "goda-term: shim: no command")
		return 127
	}
	path, err := exec.LookPath(args[0])
	if err != nil {
		fmt.Fprintln(os.Stderr, "goda-term:", err)
		return 127
	}
	master, slave, err := pty.Open()
	if err != nil {
		fmt.Fprintln(os.Stderr, "goda-term: shim:", err)
		return 127
	}
	defer master.Close()
	s := &session{
		w:      &writer{editor: os.Getenv(EnvEditor), pid: uint32(os.Getpid())},
		master: master,
		images: os.Getenv(EnvCell) != "",
	}
	s.cw, s.ch = cellSize(os.Getenv(EnvCell))
	ws, err := getWinsize(os.Stdin.Fd())
	if err != nil || ws.row == 0 || ws.col == 0 {
		ws = winsize{row: 24, col: 80}
	}
	ws = s.withPixels(ws)
	_ = setWinsize(slave.Fd(), ws)

	cmd := exec.Command(path, args[1:]...)
	cmd.Args[0] = args[0]
	cmd.Env = environ()
	cmd.Stdin, cmd.Stdout, cmd.Stderr = slave, slave, slave
	// Its own session, with the terminal as its controlling terminal (fd
	// 0 of the command).
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true, Ctty: 0}
	if err := cmd.Start(); err != nil {
		slave.Close()
		fmt.Fprintln(os.Stderr, "goda-term:", err)
		return 127
	}
	slave.Close()
	s.w.started(cmd.Process.Pid)

	if old, err := makeRaw(os.Stdin.Fd()); err == nil {
		defer ioctl(os.Stdin.Fd(), setTermios, uintptr(unsafe.Pointer(old)))
	}
	if s.images {
		s.f = s.w.filter(s.cw, s.ch, int(ws.row), int(ws.col))
	}

	winch := make(chan os.Signal, 1)
	signal.Notify(winch, syscall.SIGWINCH)
	defer signal.Stop(winch)
	go s.resize(winch)
	go s.keys()
	done := make(chan struct{})
	defer close(done)
	go s.passwords(done)
	s.output()
	return exitCode(cmd.Wait())
}

// session is the run of a command in the shim: its terminal (master)
// between it and the terminal of the editor.
type session struct {
	w      *writer
	master *os.File
	// images: they are shown, in cells of cw x ch pixels, by f (nil
	// without them), under fMu.
	images bool
	cw, ch int
	fMu    sync.Mutex
	f      *kitty.Filter
	// outMu is for what is written to the terminal of the editor: the
	// output, and what the shim says between two of its writes.
	outMu sync.Mutex
	pw    password
}

// withPixels is ws with its size in pixels, when images are shown.
func (s *session) withPixels(ws winsize) winsize {
	if s.images {
		ws.x, ws.y = ws.col*uint16(s.cw), ws.row*uint16(s.ch)
	}
	return ws
}

// resize gives the size of the terminal of the editor to that of the
// command, at each signal of winch.
func (s *session) resize(winch <-chan os.Signal) {
	for range winch {
		ws, err := getWinsize(os.Stdin.Fd())
		if err != nil {
			continue
		}
		if s.f != nil {
			s.fMu.Lock()
			s.f.Rows, s.f.Cols = int(ws.row), int(ws.col)
			s.fMu.Unlock()
		}
		_ = setWinsize(s.master.Fd(), s.withPixels(ws))
	}
}

// keys gives the keys typed to the command.
func (s *session) keys() {
	buf := make([]byte, 4096)
	for {
		n, err := os.Stdin.Read(buf)
		if n > 0 {
			s.pw.typed(buf[:n])
			if _, err := s.master.Write(buf[:n]); err != nil {
				return
			}
		}
		if err != nil {
			return
		}
	}
}

// passwords tells the editor when the command reads a password (password),
// until done: checked when the output stopped a moment, as a prompt waits.
func (s *session) passwords(done <-chan struct{}) {
	tick := time.NewTicker(100 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-done:
			return
		case <-tick.C:
		}
		if !s.pw.idle(50 * time.Millisecond) {
			continue
		}
		if state := s.pw.check(reading(s.master.Fd())); state != "" {
			s.outMu.Lock()
			_, _ = os.Stdout.WriteString(s.w.notify("password", state))
			s.outMu.Unlock()
		}
	}
}

// write writes the output b.
func (s *session) write(b []byte) error {
	s.outMu.Lock()
	defer s.outMu.Unlock()
	_, err := os.Stdout.Write(b)
	s.pw.wrote(b)
	return err
}

// answer gives r to the command, as the answer of its terminal.
func (s *session) answer(r string) { _, _ = s.master.Write([]byte(r)) }

// output writes the output of the command, until it ends: without its
// images (filter), and, in Vim, with the OSC that Vim does not give to Vim
// script.
func (s *session) output() {
	var osc oscScanner
	relay := s.w.editor == "vim" || s.w.editor == "gvim"
	buf := make([]byte, 64*1024)
	for {
		n, err := s.master.Read(buf)
		if n > 0 {
			out := s.filter(buf[:n])
			if relay {
				out = osc.scan(out, func(body string) string { return s.w.relayOSC(body, s.answer) })
			}
			if s.write(out) != nil {
				break
			}
		}
		if err != nil {
			// EIO: the command and what it started closed the terminal.
			if !errors.Is(err, syscall.EIO) && !errors.Is(err, io.EOF) {
				fmt.Fprintln(os.Stderr, "goda-term: shim:", err)
			}
			break
		}
	}
	if s.f != nil {
		_ = s.write(s.f.Flush())
	}
}

// filter is the output out with the images of it as placeholders. What it
// asks about the graphics is answered.
func (s *session) filter(out []byte) []byte {
	if s.f == nil {
		return out
	}
	s.fMu.Lock()
	out = s.f.Write(out)
	responses := s.f.TakeResponses()
	s.fMu.Unlock()
	for _, r := range responses {
		s.answer(r)
	}
	return out
}

// exitCode is that of a shell for a command that ended with err.
func exitCode(err error) int {
	if exit, ok := errors.AsType[*exec.ExitError](err); ok {
		if st, ok := exit.Sys().(syscall.WaitStatus); ok && st.Signaled() {
			return 128 + int(st.Signal())
		}
		return exit.ExitCode()
	}
	if err != nil {
		return 127
	}
	return 0
}

// started tells the editor the process of the command (that of the job is
// the shim's): the directory of the shell is that of it.
func (w *writer) started(pid int) {
	_, _ = os.Stdout.WriteString(w.notify("pid", strconv.Itoa(pid)))
}
