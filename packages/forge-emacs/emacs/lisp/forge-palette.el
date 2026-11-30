;;; forge-palette.el --- Colours from the Forge theme -*- lexical-binding: t -*-
;; Reads ~/.config/forge/theme.json (dark, accent, tintHue,
;; terminalPalette) and makes the editor palette. The same code as Forge
;; Code's palette.lua, Forge Terminal's theme.c and forge-theme-sync; all
;; are checked against apps/forge-terminal/tests/palette-vectors.json, so
;; the editor, the terminal and the prompt always share their colours.

(require 'cl-lib)
(require 'json)

(defun forge-palette--hex (r g b)
  (format "#%02x%02x%02x" (floor (+ r 0.5)) (floor (+ g 0.5)) (floor (+ b 0.5))))

(defun forge-palette--rgb (hex)
  (let ((h (string-remove-prefix "#" hex)))
    (list (string-to-number (substring h 0 2) 16)
          (string-to-number (substring h 2 4) 16)
          (string-to-number (substring h 4 6) 16))))

(defun forge-palette--channel (p q tt)
  (when (< tt 0) (setq tt (1+ tt)))
  (when (> tt 1) (setq tt (1- tt)))
  (cond ((< tt (/ 1.0 6)) (+ p (* (- q p) 6 tt)))
        ((< tt 0.5) q)
        ((< tt (/ 2.0 3)) (+ p (* (- q p) (- (/ 2.0 3) tt) 6)))
        (t p)))

(defun forge-palette-hsl (h s l)
  "HSL (degrees, percent, percent) to \"#rrggbb\" (palette.lua's `hsl')."
  (let* ((h (/ (mod h 360) 360.0)) (s (/ s 100.0)) (l (/ l 100.0))
         (q (if (< l 0.5) (* l (+ 1 s)) (- (+ l s) (* l s))))
         (p (- (* 2 l) q)))
    (forge-palette--hex (* 255 (forge-palette--channel p q (+ h (/ 1.0 3))))
                        (* 255 (forge-palette--channel p q h))
                        (* 255 (forge-palette--channel p q (- h (/ 1.0 3)))))))

(defun forge-palette--byte (v)
  (min 255 (max 0 (floor (+ (* v 255) 0.5)))))

(defun forge-palette--hsl-bytes (h s l)
  "HSL to 8-bit (r g b) as CSS does it (the terminal palette's rounding)."
  (let ((s (/ s 100.0)) (l (/ l 100.0)))
    (if (= s 0)
        (let ((b (forge-palette--byte l))) (list b b b))
      (let* ((q (if (< l 0.5) (* l (+ 1 s)) (- (+ l s) (* l s))))
             (p (- (* 2 l) q))
             (k (/ h 360.0)))
        (list (forge-palette--byte (forge-palette--channel p q (+ k (/ 1.0 3))))
              (forge-palette--byte (forge-palette--channel p q k))
              (forge-palette--byte (forge-palette--channel p q (- k (/ 1.0 3)))))))))

(defun forge-palette--luminance (rgb)
  (cl-flet ((lin (v) (let ((v (/ v 255.0)))
                       (if (<= v 0.04045) (/ v 12.92) (expt (/ (+ v 0.055) 1.055) 2.4)))))
    (+ (* 0.2126 (lin (nth 0 rgb))) (* 0.7152 (lin (nth 1 rgb))) (* 0.0722 (lin (nth 2 rgb))))))

(defun forge-palette--contrast (a b)
  (let ((la (forge-palette--luminance a)) (lb (forge-palette--luminance b)))
    (/ (+ (max la lb) 0.05) (+ (min la lb) 0.05))))

(defun forge-palette-mix (a b tt)
  "Mix colour A into B; TT = 0 gives B, 1 gives A."
  (let ((ca (forge-palette--rgb a)) (cb (forge-palette--rgb b)))
    (apply #'forge-palette--hex
           (cl-mapcar (lambda (x y) (+ y (* (- x y) tt))) ca cb))))

(defun forge-palette-ansi (accent dark)
  "The terminal palette for ACCENT: plist :background :foreground :ansi
(16 colours) :hue :tint. docs/terminal-palette.md has the method."
  (let* ((c (mapcar (lambda (v) (/ v 255.0)) (forge-palette--rgb accent)))
         (r (nth 0 c)) (g (nth 1 c)) (b (nth 2 c))
         (hi (max r g b)) (lo (min r g b))
         (H 0) (S 0))
    (unless (= hi lo)
      (let ((d (- hi lo)) (l (/ (+ hi lo) 2)))
        (setq S (* 100 (if (> l 0.5) (/ d (- 2 hi lo)) (/ d (+ hi lo)))))
        (setq H (* 60 (cond ((= hi r) (+ (/ (- g b) d) (if (< g b) 6 0)))
                            ((= hi g) (+ (/ (- b r) d) 2))
                            (t (+ (/ (- r g) d) 4)))))))
    (let* ((k (if (< S 10) 0 1))
           (toward (lambda (base)
                     (if (= k 0) base
                       (let ((d (- (mod (+ (- H base) 540) 360) 180)))
                         (mod (+ base (max -25 (min 25 (/ d 2.0)))) 360)))))
           (bg (if dark (list H (* 23 k) 13.7) (list H (* 30 k) 96)))
           (fg (if dark (list H (* 30 k) 93) (list H (* 25 k) 18)))
           (start (if dark
                      (list (list H (* 20 k) 22) '(355 80 70) '(140 50 66) '(40 80 70)
                            (list (funcall toward 222) 85 74) (list (funcall toward 295) 65 76)
                            (list (funcall toward 185) 60 68) (list H (* 18 k) 82) (list H (* 14 k) 46))
                    (list (list H (* 25 k) 20) '(355 70 44) '(140 55 30) '(38 85 34)
                          (list (funcall toward 222) 70 46) (list (funcall toward 295) 50 44)
                          (list (funcall toward 185) 75 30) (list H (* 15 k) 40) (list H (* 12 k) 56))))
           (white (if dark (list H (* 30 k) 97) (list H (* 30 k) 99)))
           (exempt (if dark 0 15))
           (back (apply #'forge-palette--hsl-bytes bg))
           (readable
            (lambda (i col)
              (let ((target (cond ((= i exempt) 0) ((= i 8) 3.0) (t 4.5)))
                    (h (nth 0 col)) (s (nth 1 col)) (l (nth 2 col)) (steps 0))
                (while (and (< steps 100)
                            (< (forge-palette--contrast (forge-palette--hsl-bytes h s l) back) target))
                  (setq l (if dark (min 100 (1+ l)) (max 0 (1- l)))
                        steps (1+ steps)))
                (list h s l))))
           (out (make-vector 16 nil)))
      (dotimes (i 9) (aset out i (funcall readable i (nth i start))))
      ;; The bright colours start from the normal ones' final lightness.
      (cl-loop for i from 1 to 6
               for col = (aref out i)
               do (aset out (+ i 8)
                        (funcall readable (+ i 8)
                                 (list (nth 0 col) (nth 1 col)
                                       (if dark (min 95 (+ (nth 2 col) 8)) (max 5 (- (nth 2 col) 6)))))))
      (aset out 15 (funcall readable 15 white))
      (cl-flet ((hexed (col) (apply #'format "#%02x%02x%02x" (apply #'forge-palette--hsl-bytes col))))
        (list :background (hexed bg) :foreground (hexed fg)
              :ansi (mapcar #'hexed out) :hue H :tint k)))))

(defun forge-palette-theme-file ()
  (expand-file-name "forge/theme.json" (or (getenv "XDG_CONFIG_HOME") "~/.config")))

(defun forge-palette--read-theme ()
  (condition-case nil
      (let ((json-object-type 'alist) (json-key-type 'symbol) (json-false :false))
        (json-read-file (forge-palette-theme-file)))
    (error nil)))

(defun forge-palette-get (&optional theme)
  "The editor palette as a plist, from THEME (an alist) or theme.json."
  (let* ((tj (or theme (forge-palette--read-theme)))
         (dark (not (eq (alist-get 'dark tj) :false)))
         (acc (alist-get 'accent tj))
         (accent (downcase (if (and (stringp acc) (string-match-p "\\`#[[:xdigit:]]\\{6\\}\\'" acc)) acc "#7F8EF5")))
         (hue (let ((v (alist-get 'tintHue tj))) (if (numberp v) v 232)))
         (hsl #'forge-palette-hsl)
         p)
    (setq p (if dark
                (let* ((bg (funcall hsl hue 23 13.7)) (fg "#f4f5fb"))
                  (list :bg bg :bg-alt (funcall hsl hue 23 17) :bg-hl (funcall hsl hue 23 22)
                        :border (funcall hsl hue 20 32) :fg fg :comment (forge-palette-mix fg bg 0.42)
                        :red (funcall hsl 355 85 72) :orange (funcall hsl 25 85 70) :yellow (funcall hsl 45 80 72)
                        :green (funcall hsl 140 55 68) :cyan (funcall hsl 185 65 68) :magenta (funcall hsl 300 60 76)))
              (let* ((bg (funcall hsl hue 30 96)) (fg (funcall hsl hue 25 18)))
                (list :bg bg :bg-alt (funcall hsl hue 30 92) :bg-hl (funcall hsl hue 30 86)
                      :border (funcall hsl hue 20 70) :fg fg :comment (forge-palette-mix fg bg 0.5)
                      :red (funcall hsl 355 70 45) :orange (funcall hsl 22 80 42) :yellow (funcall hsl 42 80 34)
                      :green (funcall hsl 140 50 30) :cyan (funcall hsl 190 70 30) :magenta (funcall hsl 300 45 42)))))
    (unless (equal (alist-get 'terminalPalette tj) "classic")
      ;; The terminal's colours, and surfaces tinted toward the accent.
      (let* ((a (forge-palette-ansi accent dark))
             (h (plist-get a :hue)) (k (plist-get a :tint))
             (ansi (plist-get a :ansi))
             (bg (plist-get a :background)) (fg (plist-get a :foreground)))
        (setq p (plist-put p :ansi ansi))
        (setq p (plist-put p :bg bg))
        (setq p (plist-put p :fg fg))
        (if dark
            (setq p (plist-put (plist-put (plist-put (plist-put p :bg-alt (funcall hsl h (* 23 k) 17))
                                                     :bg-hl (funcall hsl h (* 23 k) 22))
                                          :border (funcall hsl h (* 20 k) 32))
                               :comment (forge-palette-mix fg bg 0.42)))
          (setq p (plist-put (plist-put (plist-put (plist-put p :bg-alt (funcall hsl h (* 30 k) 92))
                                                   :bg-hl (funcall hsl h (* 30 k) 86))
                                        :border (funcall hsl h (* 20 k) 70))
                             :comment (forge-palette-mix fg bg 0.5))))
        (setq p (plist-put p :red (nth 1 ansi)))
        (setq p (plist-put p :green (nth 2 ansi)))
        (setq p (plist-put p :yellow (nth 3 ansi)))
        (setq p (plist-put p :magenta (nth 5 ansi)))
        (setq p (plist-put p :cyan (nth 6 ansi)))))
    (setq p (plist-put p :dark dark))
    (setq p (plist-put p :accent accent))
    (plist-put p :sel (forge-palette-mix accent (plist-get p :bg) 0.28))))

(provide 'forge-palette)
