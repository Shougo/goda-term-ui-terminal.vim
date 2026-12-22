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
	images := os.Getenv(EnvCell) != ""
	cw, ch := cellSize(os.Getenv(EnvCell))
	w := &writer{editor: os.Getenv(EnvEditor), pid: uint32(os.Getpid())}

	master, slave, err := pty.Open()
	if err != nil {
		fmt.Fprintln(os.Stderr, "goda-term: shim:", err)
		return 127
	}
	defer master.Close()
	ws, err := getWinsize(os.Stdin.Fd())
	if err != nil || ws.row == 0 || ws.col == 0 {
		ws = winsize{row: 24, col: 80}
	}
	if images {
		ws.x, ws.y = ws.col*uint16(cw), ws.row*uint16(ch)
	}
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
	w.started(cmd.Process.Pid)

	if old, err := makeRaw(os.Stdin.Fd()); err == nil {
		defer ioctl(os.Stdin.Fd(), setTermios, uintptr(unsafe.Pointer(old)))
	}

	var mu sync.Mutex
	var f *kitty.Filter
	if images {
		f = w.filter(cw, ch, int(ws.row), int(ws.col))
	}

	// The size of the terminal of the editor, to that of the command.
	winch := make(chan os.Signal, 1)
	signal.Notify(winch, syscall.SIGWINCH)
	defer signal.Stop(winch)
	go func() {
		for range winch {
			ws, err := getWinsize(os.Stdin.Fd())
			if err != nil {
				continue
			}
			if f != nil {
				ws.x, ws.y = ws.col*uint16(cw), ws.row*uint16(ch)
				mu.Lock()
				f.Rows, f.Cols = int(ws.row), int(ws.col)
				mu.Unlock()
			}
			_ = setWinsize(master.Fd(), ws)
		}
	}()
	// The keys.
	var pw password
	go func() {
		buf := make([]byte, 4096)
		for {
			n, err := os.Stdin.Read(buf)
			if n > 0 {
				pw.typed(buf[:n])
				if _, err := master.Write(buf[:n]); err != nil {
					return
				}
			}
			if err != nil {
				return
			}
		}
	}()
	// The output, and what the shim says between two of its writes.
	var outMu sync.Mutex
	write := func(b []byte) error {
		outMu.Lock()
		defer outMu.Unlock()
		_, err := os.Stdout.Write(b)
		pw.wrote(b)
		return err
	}
	// The password read (password): checked when the output stopped a
	// moment, as a prompt waits.
	done := make(chan struct{})
	defer close(done)
	go func() {
		tick := time.NewTicker(100 * time.Millisecond)
		defer tick.Stop()
		for {
			select {
			case <-done:
				return
			case <-tick.C:
			}
			if !pw.idle(50 * time.Millisecond) {
				continue
			}
			if s := pw.check(reading(master.Fd())); s != "" {
				outMu.Lock()
				_, _ = os.Stdout.WriteString(w.notify("password", s))
				outMu.Unlock()
			}
		}
	}()

	// Vim: the OSC of the job, which it does not give to Vim script.
	var osc oscScanner
	relay := w.editor == "vim" || w.editor == "gvim"

	buf := make([]byte, 64*1024)
	for {
		n, err := master.Read(buf)
		if n > 0 {
			out := buf[:n]
			if f != nil {
				mu.Lock()
				out = f.Write(buf[:n])
				responses := f.TakeResponses()
				mu.Unlock()
				for _, r := range responses {
					_, _ = master.Write([]byte(r))
				}
			}
			if relay {
				out = osc.scan(out, func(body string) string {
					return w.relayOSC(body, func(r string) { _, _ = master.Write([]byte(r)) })
				})
			}
			if werr := write(out); werr != nil {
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
	if f != nil {
		_ = write(f.Flush())
	}
	err = cmd.Wait()
	var exit *exec.ExitError
	if errors.As(err, &exit) {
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
