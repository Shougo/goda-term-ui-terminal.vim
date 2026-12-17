package shim

import (
	"bytes"
	"encoding/json"
	"strings"
)

// relayed are the OSC that the shim gives to Vim, which gives no OSC of a
// terminal to Vim script (Neovim does: TermRequest), by their number: the
// state of the program (7501), the notifications (9 with the progress of
// ConEmu 9;4, and 777) and the marks of the prompt (133).
var relayed = []string{"7501", "9", "777", "133"}

// maxOSC is the length of the longest OSC body relayed: Vim does not call
// the terminal API for an OSC 51 much longer (see chunk).
const maxOSC = chunk

// statusReply is the answer to "ESC ] 7501 ; ? ST": what is understood (as
// s:status_reply of autoload/goda_term/ui/terminal.vim).
const statusReply = "\x1b]7501;?:states=idle,working,done,blocked,error" +
	":kinds=permission,question,auth\x1b\\"

// oscScanner finds the OSC in the output of the job, a sequence split
// between two reads too. Not safe for concurrent use.
type oscScanner struct {
	// in: in an OSC, its body so far in body (nil: too long, skipped).
	in   bool
	body []byte
	// esc: the last byte was an ESC (in an OSC: maybe the start of ST).
	esc bool
}

// scan is out with what relay gives for each OSC that ends in it, right
// after its end: where the cursor is when the job wrote it.
func (s *oscScanner) scan(out []byte, relay func(body string) string) []byte {
	var res []byte
	start := 0
	for i := 0; i < len(out); i++ {
		c := out[i]
		if !s.in {
			if s.esc && c == ']' {
				s.in, s.body = true, []byte{}
			}
			s.esc = c == 0x1b
			if !s.in && !s.esc {
				// To the next ESC.
				j := bytes.IndexByte(out[i:], 0x1b)
				if j < 0 {
					break
				}
				i += j - 1
			}
			continue
		}
		switch {
		case c == 0x07, s.esc && c == '\\':
			// Its end.
		case s.esc:
			// Another sequence ends it (as in a terminal), unrelayed: ESC
			// ] starts a new one.
			s.in, s.body, s.esc = c == ']', nil, c == 0x1b
			if s.in {
				s.body = []byte{}
			}
			continue
		case c == 0x1b:
			s.esc = true
			continue
		default:
			if s.body != nil {
				if len(s.body) < maxOSC {
					s.body = append(s.body, c)
				} else {
					s.body = nil
				}
			}
			continue
		}
		body := s.body
		s.in, s.body, s.esc = false, nil, false
		if body != nil {
			if r := relay(string(body)); r != "" {
				res = append(res, out[start:i+1]...)
				res = append(res, r...)
				start = i + 1
			}
		}
	}
	if res == nil {
		return out
	}
	return append(res, out[start:]...)
}

// relayOSC is what the shim does with the OSC body of the job for Vim: the
// call of Tapi_goda_term_osc() with it (OSC 51), for those relayed; "" for
// the others. The query of OSC 7501 is answered here (reply).
func (w *writer) relayOSC(body string, reply func(string)) string {
	num, _, _ := strings.Cut(body, ";")
	found := false
	for _, r := range relayed {
		if num == r {
			found = true
		}
	}
	if !found {
		return ""
	}
	if body == "7501;?" {
		reply(statusReply)
		return ""
	}
	arg, _ := json.Marshal(body)
	return "\x1b]51;[\"call\",\"Tapi_goda_term_osc\"," + string(arg) + "]\x07"
}
