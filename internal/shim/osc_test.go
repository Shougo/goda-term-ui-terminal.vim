package shim

import (
	"strings"
	"testing"
)

func TestOSCScan(t *testing.T) {
	w := &writer{editor: "vim"}
	call := func(body string) string {
		return "\x1b]51;[\"call\",\"Tapi_goda_term_osc\",\"" + body + "\"]\x07"
	}
	for _, tt := range []struct{ in, want string }{
		{"a\x1b]7501;state=done\x1b\\b", "a\x1b]7501;state=done\x1b\\" + call("7501;state=done") + "b"},
		{"\x1b]9;hi\x07", "\x1b]9;hi\x07" + call("9;hi")},
		{"\x1b]777;notify;T;B\x07\x1b]133;A\x07", "\x1b]777;notify;T;B\x07" + call("777;notify;T;B") + "\x1b]133;A\x07" + call("133;A")},
		// Not relayed: others, the query (answered), and one ended by
		// another sequence.
		{"\x1b]7;file:///tmp\x07\x1b]0;title\x07", "\x1b]7;file:///tmp\x07\x1b]0;title\x07"},
		{"\x1b]7501;?\x1b\\", "\x1b]7501;?\x1b\\"},
		{"\x1b]9;x\x1b[m\x1b]9;y\x07", "\x1b]9;x\x1b[m\x1b]9;y\x07" + call("9;y")},
		{"\x1b]9;x\x1b\x1b]9;y\x07", "\x1b]9;x\x1b\x1b]9;y\x07" + call("9;y")},
		{"\x1b]9;" + strings.Repeat("x", maxOSC) + "\x07", "\x1b]9;" + strings.Repeat("x", maxOSC) + "\x07"},
		// Quotes in JSON.
		{"\x1b]9;\"\x07", "\x1b]9;\"\x07" + call("9;\\\"")},
	} {
		var replies []string
		relay := func(body string) string {
			return w.relayOSC(body, func(r string) { replies = append(replies, r) })
		}
		var s oscScanner
		if got := string(s.scan([]byte(tt.in), relay)); got != tt.want {
			t.Errorf("scan(%q) = %q, want %q", tt.in, got, tt.want)
		}
		// Split anywhere: the same.
		for i := range len(tt.in) {
			var s oscScanner
			got := string(s.scan([]byte(tt.in[:i]), relay)) + string(s.scan([]byte(tt.in[i:]), relay))
			if got != tt.want {
				t.Errorf("scan(%q) split at %d = %q, want %q", tt.in, i, got, tt.want)
			}
		}
		if strings.Contains(tt.in, "7501;?") != (len(replies) > 0) {
			t.Errorf("scan(%q): replies %q", tt.in, replies)
		}
	}
}
