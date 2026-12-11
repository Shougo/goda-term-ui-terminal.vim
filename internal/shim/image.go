package shim

import (
	"image"
	"image/draw"
)

// scale is img at w x h pixels, not alpha premultiplied (image_add() of
// Vim): each pixel the mean of those of img it covers (the nearest one,
// when it is larger). The copy of goda-term-ui-shell.vim's.
func scale(img image.Image, w, h int) *image.NRGBA {
	b := img.Bounds()
	src := image.NewNRGBA(image.Rect(0, 0, b.Dx(), b.Dy()))
	draw.Draw(src, src.Bounds(), img, b.Min, draw.Src)
	if b.Dx() == w && b.Dy() == h {
		return src
	}
	sw, sh := b.Dx(), b.Dy()
	dst := image.NewNRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		y0, y1 := y*sh/h, max((y+1)*sh/h, y*sh/h+1)
		for x := range w {
			x0, x1 := x*sw/w, max((x+1)*sw/w, x*sw/w+1)
			// The colors weighed by their alpha, as premultiplied.
			var r, g, bl, a, n uint64
			for sy := y0; sy < y1; sy++ {
				for sx := x0; sx < x1; sx++ {
					p := src.Pix[sy*src.Stride+sx*4:]
					pa := uint64(p[3])
					r += uint64(p[0]) * pa
					g += uint64(p[1]) * pa
					bl += uint64(p[2]) * pa
					a += pa
					n++
				}
			}
			d := dst.Pix[y*dst.Stride+x*4:]
			if a > 0 {
				d[0], d[1], d[2] = uint8(r/a), uint8(g/a), uint8(bl/a)
			}
			d[3] = uint8(a / n)
		}
	}
	return dst
}
