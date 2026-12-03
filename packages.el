;; -*- no-byte-compile: t; -*-
;;; $DOOMDIR/packages.el

;; To install a package with Doom you must declare them here and run 'doom sync'
;; on the command line, then restart Emacs for the changes to take effect -- or
;; use 'M-x doom/reload'.


;; To install SOME-PACKAGE from MELPA, ELPA or emacsmirror:
;(package! some-package)

;; To install a package directly from a remote git repo, you must specify a
;; `:recipe'. You'll find documentation on what `:recipe' accepts here:
;; https://github.com/radian-software/straight.el#the-recipe-format
;(package! another-package
;  :recipe (:host github :repo "username/repo"))

;; If the package you are trying to install does not contain a PACKAGENAME.el
;; file, or is located in a subdirectory of the repo, you'll need to specify
;; `:files' in the `:recipe':
;(package! this-package
;  :recipe (:host github :repo "username/repo"
;           :files ("some-file.el" "src/lisp/*.el")))

;; If you'd like to disable a package included with Doom, you can do so here
;; with the `:disable' property:
;(package! builtin-package :disable t)

;; You can override the recipe of a built in package without having to specify
;; all the properties for `:recipe'. These will inherit the rest of its recipe
;; from Doom or MELPA/ELPA/Emacsmirror:
;(package! builtin-package :recipe (:nonrecursive t))
;(package! builtin-package-2 :recipe (:repo "myfork/package"))

;; Specify a `:branch' to install a package from a particular branch or tag.
;; This is required for some packages whose default branch isn't 'master' (which
;; our package manager can't deal with; see radian-software/straight.el#279)
;(package! builtin-package :recipe (:branch "develop"))

;; Use `:pin' to specify a particular commit to install.
;(package! builtin-package :pin "1a2b3c4d5e")


;; Doom's packages are pinned to a specific commit and updated from release to
;; release. The `unpin!' macro allows you to unpin single packages...
;(unpin! pinned-package)
;; ...or multiple packages
;(unpin! pinned-package another-pinned-package)
;; ...Or *all* packages (NOT RECOMMENDED; will likely break things)
;(unpin! t)

(package! ef-themes)
(package! org-random-todo)
(package! beacon)
(package! iscroll)
(package! diminish)
(package! vertico-posframe)
(package! graphviz-dot-mode)
(package! uiua-ts-mode
  :recipe (:host github :repo "crmsnbleyd/uiua-ts-mode"))
(package! spacious-padding)
(package! aas)
(package! dashboard)

;; (package! combobulate)  ; Disabled due to SSH submodule issue
(package! lsp-treemacs)
(package! ormolu)

(package! lsp-haskell
  :recipe (:host github
           :repo "magthe/lsp-haskell"
  :branch "master"))

(package! haskell-lite
  :recipe (:local-repo "~/other/haskell-lite"))

;; Local tree: upstream Tidal + prog-mode patch (no haskell-mode).
;; Haskell lib lives in ~/other/Tidal/tidal.env (package-env).
(package! tidal
  :recipe (:local-repo "~/other/Tidal"
           :files ("tidal.el")))

;(package! haskell-lsp
;  :recipe (:host github
;           :repo "emacs-lsp/lsp-haskell"
;           :branch "master"))
;

(package! gptel
  :recipe (:host github
           :repo "karthink/gptel"
           :branch "master"))


; https://github.com/doomemacs/doomemacs/issues/8089
(package! compat :pin "9a234d0")

(package! exec-path-from-shell)

;; pi-coding-agent: Emacs Lisp frontend for pi
;; Elisp package from remote GitHub; Node CLI backend via npm (@mariozechner/pi-coding-agent)
(package! pi-coding-agent
  :recipe (:host github :repo "dnouri/pi-coding-agent"))

;; Live Markdown preview (GitHub CSS + Mermaid + MathJax) via xwidget WebKit
;; Requires Emacs built with xwidgets. See loom/markdown-xwidget.md
(package! markdown-xwidget
  :recipe (:host github
           :repo "cfclrk/markdown-xwidget"
           :files (:defaults "resources")))



;; Fuzzy finder front-end — fzf runs in a terminal buffer, so it works
;; where eshell pipes cannot (GUI Emacs has no controlling tty).
;; Runner-requested 2026-10-17 for shared trail filtering.
;; See buff/emacs.md; binary is Homebrew's fzf.
(package! fzf
  :recipe (:host github :repo "emacsmirror/fzf"))

;; Annotation packages ⟜ loom/annotations.md (kimi task via magpie, 2026-11-02)
;; retired 3 Nov 2026 (annotation unwind; coffee loom/annotation-unwind.md) — packages stay
;; installed on disk, no longer fronted by config.
;; (package! simply-annotate)
;; (package! org-remark)

(package! websocket)
(package! keymap-popup
  :recipe (:host nil :repo "https://git.thanosapollo.org/emacs-keymap-popup"))
(package! hermes
  :recipe (:local-repo "~/other/emacs-hermes"
           :files ("lisp/*.el")))
