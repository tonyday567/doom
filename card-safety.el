;;; card-safety.el --- scratch buffer/disk drift safety experiment -*- lexical-binding: t; no-byte-compile: t; -*-

;; Status: production integration of the tested scratch floor + B.
;; Experiment: ~/coffee/loom/buffer-drift.md (25/25, 3 Nov 2026);
;; integration parcel: ~/coffee/loom/buffer-drift-integration.md.
;; Loaded from ~/.config/doom/config.el; self-installs on load (idempotent).
;; Convention A code is present but inert (strategy default `prompt'; parked phase 2).
;; First proven in a private daemon, then in a private daemon on the runner's real
;; Doom configuration, then preflighted live.
;;
;; The two readers, never averaged into one "dirty":
;;   (buffer-modified-p)            t    = text in the buffer, not on disk
;;   (verify-visited-file-modtime)  nil  = disk moved under the buffer
;; States: no-buffer / clean-current / stale-clean / dirty-current / dirty-moved
;;
;; Parts:
;;   floor   two-reader preflight `card-safety-probe', snapshot pair
;;           `card-safety-snapshot', drift table `card-drift-status', and the
;;           bounded default-refusing prompts.
;;           Emacs 30.2 note, source-verified (files.el): `basic-save-buffer'
;;           asks a bare `yes-or-no-p' ("has changed since visited or saved.
;;           Save anyway?"); it no longer calls
;;           `ask-user-about-supersession-threat'.  So the guard intercepts
;;           `yes-or-no-p' (by prompt text) and also bounds the filelock-path
;;           `ask-user-about-supersession-threat' prompt.
;;   B       `card-safety-checkpoint' / `card-safety-refresh' (write discipline;
;;           no merge engine).
;;   A       `card-safety-supersession-strategy' = merge: one
;;           `git merge-file -p --diff3 ours base theirs' call against a shadow
;;           base; clean merges land, conflicts park beside the snapshots.
;;   extras  `card-safety-bound-extra-prompts': also bound the revert and
;;           kill-buffer prompts in the same style (experiment).
;;
;; Evidence: `card-safety--trace-log' (newest first); `card-safety-trace-dump'.

;;; Code:

(require 'cl-lib)

(defconst card-safety-version "2026-11-03")

(defgroup card-safety nil
  "Scratch buffer/disk drift safety."
  :prefix "card-safety-" :group 'files)

(defcustom card-safety-snapshot-dir
  (expand-file-name "~/.config/emacs/.local/state/card-safety/snapshots/")
  "Where snapshot pairs land; one stamped subdirectory per take."
  :type 'directory)

(defcustom card-safety-shadow-dir
  (expand-file-name "~/.config/emacs/.local/state/card-safety/shadow/")
  "Where shadow bases (last common version per file) are kept."
  :type 'directory)

(defcustom card-safety-ask-timeout 15
  "Seconds a bounded prompt waits for an answer.  On timeout: refuse."
  :type 'number)

(defcustom card-safety-supersession-strategy 'prompt
  "Behaviour when a save meets a moved disk.
`prompt' = bounded yes/no, default refuse.  `merge' = one
`git merge-file -p --diff3' call; clean merges land, conflicts park."
  :type '(choice (const prompt) (const merge)))

(defcustom card-safety-bound-extra-prompts nil
  "When non-nil, also bound the revert and kill-buffer prompts (extras)."
  :type 'boolean)

(defvar card-safety-shadow-saves nil
  "When non-nil, advance the shadow base on visit and on every successful save.")

(defvar card-safety-guard-active nil
  "Non-nil while the bounded-prompt guard is installed.")

(defvar card-safety--trace-log nil
  "Newest-first trace of guard decisions, checkpoints and snapshot takes.")

(defvar card-safety--save-approval nil
  "During an approved save, the file whose mid-save filelock ask is inherited.
Scoped to one save by advice around `basic-save-buffer'.  Doom configs raise a
second, C-level supersession ask during the write (measured); when the save
gate (or a clean merge) was already approved for this file, that ask inherits
the answer instead of prompting again.")

(defun card-safety--trace (fmt &rest args)
  "Append one evidence line to `card-safety--trace-log'."
  (push (format "[%s] %s" (format-time-string "%H:%M:%S.%3N") (apply #'format fmt args))
        card-safety--trace-log))

(defun card-safety-trace-dump ()
  "Return the trace log, newest first."
  (mapconcat #'identity card-safety--trace-log "\n"))

(defun card-safety-trace-clear ()
  "Clear the trace log."
  (interactive)
  (setq card-safety--trace-log nil))

;;; the two readers

(defun card-safety-state (buffer)
  "State of BUFFER (a buffer or a name) from the two readers, never averaged."
  (let ((b (if (bufferp buffer) buffer (get-buffer buffer))))
    (cond
     ((not (buffer-live-p b)) 'no-buffer)
     ((not (buffer-file-name b)) 'not-a-file-buffer)
     ((and (buffer-modified-p b) (verify-visited-file-modtime b)) 'dirty-current)
     ((buffer-modified-p b) 'dirty-moved)
     ((not (verify-visited-file-modtime b)) 'stale-clean)
     (t 'clean-current))))

(defun card-safety-probe (file)
  "One-eval preflight for FILE: \"state|modified|verified|size|path\".
Made for `emacsclient -e' from a shell or a seat: no buffer -> no-buffer|nil|t|0|FILE."
  (let* ((buf (and (stringp file) (find-buffer-visiting file)))
         (state (if (buffer-live-p buf) (card-safety-state buf) 'no-buffer)))
    (format "%s|%s|%s|%s|%s"
            state
            (if (buffer-live-p buf) (if (buffer-modified-p buf) "t" "nil") "nil")
            (if (buffer-live-p buf) (if (verify-visited-file-modtime buf) "t" "nil") "t")
            (if (buffer-live-p buf) (buffer-size buf) "0")
            file)))

(defun card-safety-readers (file)
  "Plist form of the two readers (+size) for FILE; `card-safety-probe' is the string form."
  (let ((buf (and (stringp file) (find-buffer-visiting file))))
    (list :state (if (buffer-live-p buf) (card-safety-state buf) 'no-buffer)
          :modified (and (buffer-live-p buf) (buffer-modified-p buf))
          :verified (and (buffer-live-p buf) (verify-visited-file-modtime buf))
          :size (and (buffer-live-p buf) (buffer-size buf)))))

(defun card-drift-status ()
  "Standalone drift table for every file buffer.
Fills *card-drift* and returns the table as a string."
  (interactive)
  (let* ((rows (cl-loop for b in (buffer-list)
                        when (buffer-file-name b)
                        collect (list (buffer-name b)
                                      (buffer-file-name b)
                                      (buffer-size b)
                                      (buffer-modified-p b)
                                      (verify-visited-file-modtime b)
                                      (card-safety-state b))))
         (lines (cons (format "# card-drift-status %s  emacs %s pid %s  %d file buffer(s)"
                              (format-time-string "%Y-%m-%dT%H:%M:%S%z")
                              emacs-version (emacs-pid) (length rows))
                      (cons "# name | size | modified | verified | state | file"
                            (mapcar (lambda (r)
                                      (format "%s | %d | %s | %s | %s | %s"
                                              (nth 0 r) (nth 2 r)
                                              (if (nth 3 r) "t" "nil")
                                              (if (nth 4 r) "t" "nil")
                                              (nth 5 r) (nth 1 r)))
                                    rows))))
         (text (concat (mapconcat #'identity lines "\n") "\n")))
    (with-current-buffer (get-buffer-create "*card-drift*")
      (erase-buffer)
      (insert text)
      (goto-char (point-min)))
    (when (called-interactively-p 'any)
      (message "card-drift-status: %d file buffer(s)" (length rows)))
    text))

;;; snapshots

(defun card-safety--stamped-dir (tag)
  "Create and return a fresh stamped snapshot directory."
  (let* ((base (expand-file-name
                (format "%s-%s" (format-time-string "%Y%m%d-%H%M%S") tag)
                (expand-file-name card-safety-snapshot-dir)))
         (dir base) (n 1))
    (while (file-exists-p dir)
      (setq n (1+ n) dir (format "%s-%d" base n)))
    (make-directory dir t)
    dir))

(defun card-safety-snapshot (file &optional tag)
  "Snapshot pair before any merge or lossy branch.
Writes buffer text, the disk copy, a diff, the shadow base when known, and a
meta line, into a stamped directory under `card-safety-snapshot-dir'.
Returns the directory.  Never prompts, never saves."
  (let* ((buf (find-buffer-visiting file))
         (tag (or tag "snapshot"))
         (dir (card-safety--stamped-dir tag))
         (name (file-name-nondirectory file))
         (emacs-txt (expand-file-name (concat name ".emacs.txt") dir))
         (file-copy (expand-file-name (concat name ".file") dir))
         (diff-file (expand-file-name (concat name ".diff") dir))
         (shadow (card-safety--shadow-path file))
         (base-copy (expand-file-name (concat name ".base") dir))
         (meta (expand-file-name "meta.txt" dir)))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (let ((coding-system-for-write 'utf-8-unix))
          (save-restriction
            (widen)
            (write-region (point-min) (point-max) emacs-txt nil 'silent)))))
    (when (file-exists-p file)
      (copy-file file file-copy t))
    (when (and (file-exists-p shadow) (file-exists-p file-copy))
      (copy-file shadow base-copy t))
    (when (and (file-exists-p file-copy) (file-exists-p emacs-txt))
      (with-temp-file diff-file
        (call-process "diff" nil t nil "-u" file-copy emacs-txt)))
    (with-temp-file meta
      (insert (format "tag: %s\ntime: %s\nemacs: %s pid: %s\nfile: %s\nreaders: %s\n"
                      tag (format-time-string "%Y-%m-%dT%H:%M:%S%z")
                      emacs-version (emacs-pid) file
                      (if (buffer-live-p buf)
                          (format "state=%s modified=%s verified=%s size=%s"
                                  (card-safety-state buf)
                                  (buffer-modified-p buf)
                                  (verify-visited-file-modtime buf)
                                  (buffer-size buf))
                        "no-buffer"))))
    (card-safety--trace "snapshot %s -> %s" tag dir)
    dir))

;;; shadow bases (for convention A)

(defun card-safety--shadow-path (file)
  "Path of the shadow base for FILE."
  (expand-file-name
   (concat (substring (secure-hash 'sha1 (file-name-directory (expand-file-name file))) 0 8)
           "-" (file-name-nondirectory file))
   (expand-file-name card-safety-shadow-dir)))

(defun card-safety--shadow-update (file)
  "Advance the shadow base for FILE to its current disk content."
  (when (and file (file-exists-p file))
    (let ((p (card-safety--shadow-path file)))
      (make-directory (file-name-directory p) t)
      (copy-file file p t)
      (card-safety--trace "shadow %s -> %s" file p)
      p)))

(defun card-safety--shadow-on-visit ()
  (when (and card-safety-shadow-saves buffer-file-name)
    (card-safety--shadow-update buffer-file-name)))

(defun card-safety--shadow-on-save ()
  (when (and card-safety-shadow-saves buffer-file-name)
    (card-safety--shadow-update buffer-file-name)))

;;; bounded asks

(defun card-safety--ask-bounded (prompt)
  "Ask PROMPT with `card-safety-ask-timeout'; t only for an answered yes.
No, timeout, or any failure to ask returns nil (refuse)."
  (condition-case err
      (let ((use-dialog-box nil))
        (y-or-n-p-with-timeout prompt card-safety-ask-timeout nil))
    (error
     (card-safety--trace "ask-error %S" err)
     nil)))

(defun card-safety--classify-prompt (prompt)
  "Class of PROMPT when the guard owns it; nil means pass through."
  (and (stringp prompt)
       (cond ((string-match-p "changed since visited or saved" prompt)
              'save-supersession)
             ((string-match-p "changed on disk; really edit the buffer" prompt)
              'modify-supersession)
             ((and card-safety-bound-extra-prompts
                   (string-match-p "Discard edits and reread from" prompt))
              'revert-modified)
             ((and card-safety-bound-extra-prompts
                   (string-match-p "Revert buffer from file" prompt))
              'revert-clean)
             (t nil))))

(defun card-safety--save-context (orig &rest args)
  "Scope the save-approval inheritance to the dynamic extent of one save."
  (let ((card-safety--save-approval nil))
    (apply orig args)))

;;; the save gate (yes-or-no-p advice)

(defun card-safety--yes-or-no-advice (orig prompt &rest args)
  "Intercept the prompts the guard owns; everything else passes through."
  (if (not card-safety-guard-active)
      (apply orig prompt args)
    (let ((class (card-safety--classify-prompt prompt)))
      (pcase class
        ('save-supersession (card-safety--handle-save-supersession prompt))
        ('revert-modified (card-safety--handle-revert prompt))
        ('revert-clean (card-safety--handle-revert prompt))
        (_ (apply orig prompt args))))))

(defun card-safety--handle-save-supersession (_prompt)
  "The save gate: snapshot pair, then the configured strategy.
Return t to let the save proceed; nil makes `basic-save-buffer' refuse with
its own `Save not confirmed'.  Any strategy failure signals `file-supersession'."
  (let* ((file buffer-file-name)
         (snap (card-safety-snapshot file "supersession")))
    (card-safety--trace "save-supersession file=%s strategy=%s snap=%s"
                        file card-safety-supersession-strategy snap)
    (pcase card-safety-supersession-strategy
      ('merge
       (card-safety--merge-save file snap)
       (setq card-safety--save-approval (expand-file-name file))
       (card-safety--trace "save-supersession merged (save proceeds)")
       t)
      (_
       (if (card-safety--ask-bounded
            (format "%s has changed since visited or saved.  Save anyway? [no answer in %ss refuses; snapshots: %s] "
                    (file-name-nondirectory file) card-safety-ask-timeout snap))
           (progn
             (setq card-safety--save-approval (expand-file-name file))
             (card-safety--trace "save-supersession allowed") t)
         (message "card-safety: save of %s refused; snapshots at %s" file snap)
         (card-safety--trace "save-supersession refused")
         nil)))))

(defun card-safety--merge-fail (file snap reason &optional out)
  "Park a failed/conflicted merge beside the snapshots and refuse the save."
  (let ((side (expand-file-name (concat (file-name-nondirectory file) ".merged.diff3") snap)))
    (when (and out (buffer-live-p out))
      (with-current-buffer out
        (let ((coding-system-for-write 'utf-8-unix))
          (write-region (point-min) (point-max) side nil 'silent))))
    (card-safety--trace "merge-fail file=%s reason=%s side=%s" file reason side)
    (message "card-safety: merge did not resolve (%s); save refused; material at %s" reason snap)
    (signal 'file-supersession (list (format "%s merge unresolved (%s); snapshots: %s" file reason snap)))))

(defun card-safety--merge-save (file snap)
  "One `git merge-file -p --diff3 ours base theirs' call.
ours = buffer text in SNAP, base = shadow base, theirs = disk copy in SNAP.
Clean: replace the buffer text with the merge (the save then writes it).
Any conflict or failure: park the marked output and signal `file-supersession'."
  (let* ((name (file-name-nondirectory file))
         (ours (expand-file-name (concat name ".emacs.txt") snap))
         (theirs (expand-file-name (concat name ".file") snap))
         (shadow (card-safety--shadow-path file))
         (base (if (file-exists-p shadow)
                   shadow
                 (expand-file-name (concat name ".base") snap)))
         (out (generate-new-buffer "*card-safety-merge*"))
         (rc nil))
    (unwind-protect
        (progn
          (cond
           ((not (file-exists-p ours))
            (card-safety--merge-fail file snap "no ours text"))
           ((not (file-exists-p base))
            (card-safety--merge-fail file snap "no base (no shadow)"))
           ((not (file-exists-p theirs))
            (card-safety--merge-fail file snap "no theirs copy"))
           (t
            (setq rc (condition-case err
                         (call-process "git" nil out nil "merge-file" "-p" "--diff3"
                                       ours base theirs)
                       (error (card-safety--trace "merge-error %S" err) 'error)))
            (cond
             ((eq rc 0)
              (with-current-buffer (find-buffer-visiting file)
                (let ((pt (point)))
                  (erase-buffer)
                  (insert-buffer-substring out)
                  (goto-char (min pt (point-max)))))
              (card-safety--trace "merge clean file=%s (rc=0)" file)
              (message "card-safety: merged clean on save (%s)" file))
             ((integerp rc)
              (card-safety--merge-fail file snap (format "conflict rc=%s" rc) out))
             (t
              (card-safety--merge-fail file snap "merge call failed"))))))
      (kill-buffer out))))

;;; the filelock-path supersession prompt (modification attempt)

(defun card-safety--bounded-supersession-edit (filename)
  "Bounded stand-in for `ask-user-about-supersession-threat' (filelock path).
Snapshot pair; bounded ask: y -> return (modification proceeds); n or timeout
-> signal `file-supersession' (edit refused)."
  (if (equal card-safety--save-approval (expand-file-name filename))
      (progn
        (setq buffer-backed-up nil)
        (card-safety--trace "modify-supersession inherited save approval file=%s" filename)
        t)
    (let ((snap (card-safety-snapshot filename "modify-supersession")))
      (card-safety--trace "modify-supersession file=%s" filename)
      (if (card-safety--ask-bounded
           (format "%s changed on disk; really edit the buffer? [no answer in %ss refuses; snapshots: %s] "
                   (file-name-nondirectory filename) card-safety-ask-timeout snap))
          (progn (card-safety--trace "modify-supersession allowed") t)
        (message "card-safety: edit of %s refused; snapshots at %s" filename snap)
        (card-safety--trace "modify-supersession refused")
        (signal 'file-supersession (list "File changed on disk" filename))))))

(defun card-safety--aus-advice (orig filename)
  (if (not card-safety-guard-active)
      (funcall orig filename)
    (card-safety--bounded-supersession-edit filename)))

;;; revert + kill (lifeboats; prompts bounded under extras)

(defun card-safety--before-revert ()
  "before-revert-hook: lifeboat for a modified file buffer about to be reverted."
  (when (and buffer-file-name (buffer-modified-p))
    (card-safety-snapshot buffer-file-name "revert")))

(defun card-safety--handle-revert (prompt)
  "Bound a revert prompt; snapshot first when edits would die.  nil refuses."
  (when (and buffer-file-name (buffer-modified-p))
    (card-safety-snapshot buffer-file-name "revert"))
  (if (card-safety--ask-bounded
       (format "%s [no answer in %ss refuses] " prompt card-safety-ask-timeout))
      (progn (card-safety--trace "revert allowed") t)
    (message "card-safety: revert of %s refused (no answer); buffer kept" buffer-file-name)
    (card-safety--trace "revert refused")
    nil))

(defun card-safety--kill-query ()
  "kill-buffer-query-functions: lifeboat snapshot before a modified file buffer dies."
  (when (and buffer-file-name (buffer-modified-p))
    (card-safety-snapshot buffer-file-name "kill"))
  t)

(defun card-safety--rmc-advice (orig prompt &rest args)
  "Bound the modified-buffer kill prompt (`read-multiple-choice')."
  (if (not (and card-safety-guard-active card-safety-bound-extra-prompts
                (stringp prompt)
                (string-match-p "modified; kill anyway" prompt)))
      (apply orig prompt args)
    (if (card-safety--ask-bounded
         (format "%s [no answer in %ss keeps the buffer; y kills without saving] "
                 prompt card-safety-ask-timeout))
        (progn (card-safety--trace "kill prompt allowed (bounded)") (list ?y "yes" "kill buffer without saving"))
      (card-safety--trace "kill prompt refused (bounded)")
      (message "card-safety: kill refused (no answer); buffer kept")
      (list ?n "no" "exit without doing anything"))))

;;; convention B: checkpoint and refresh

(defun card-safety-checkpoint (file)
  "Convention B: make FILE safe to write from another writer (a seat).
Returns a plist; :action is one of no-buffer clear refreshed saved residual.
- dirty-current -> save the live buffer (the checkpoint)
- stale-clean   -> refresh it from disk
- dirty-moved   -> cannot checkpoint without an engine: snapshot pair, defer
- clean-current -> nothing to do"
  (let* ((buf (find-buffer-visiting file))
         (state (if (buffer-live-p buf) (card-safety-state buf) 'no-buffer))
         (action nil) (announce nil))
    (pcase state
      ('no-buffer
       (setq action 'no-buffer
             announce (format "checkpoint: no live buffer for %s; write freely" file)))
      ('clean-current
       (setq action 'clear
             announce (format "checkpoint: %s clean and current; write freely" file)))
      ('stale-clean
       (setq action 'refreshed
             announce (format "checkpoint: refreshed stale-clean buffer %s before write" file))
       (with-current-buffer buf (revert-buffer t t)))
      ('dirty-current
       (setq action 'saved
             announce (format "checkpoint: saved live buffer %s before write" file))
       (with-current-buffer buf (save-buffer)))
      ('dirty-moved
       (let ((snap (card-safety-snapshot file "checkpoint-residual")))
         (setq action 'residual
               announce (format "checkpoint: %s has both sides moved; pair at %s; write deferred" file snap))))
      (_
       (setq action 'other
             announce (format "checkpoint: %s state %s" file state))))
    (card-safety--trace "checkpoint file=%s state=%s action=%s" file state action)
    (list :action action :state state :announce announce :file file)))

(defun card-safety-refresh (file)
  "After a seat write: refresh a clean stale buffer from disk; never clobber edits.
Returns one of no-buffer current refreshed kept-dirty."
  (let* ((buf (find-buffer-visiting file))
         (state (if (buffer-live-p buf) (card-safety-state buf) 'no-buffer)))
    (pcase state
      ('no-buffer 'no-buffer)
      ('clean-current 'current)
      ('stale-clean
       (with-current-buffer buf (revert-buffer t t))
       (card-safety--trace "refresh %s refreshed" file)
       'refreshed)
      (_
       (card-safety--trace "refresh %s kept-dirty" file)
       'kept-dirty))))

;;; test helpers

(defun card-safety-test-inject (keys &optional delay)
  "Test helper: deliver KEYS (a string) as input after DELAY seconds."
  (run-at-time (or delay 2) nil
               (lambda ()
                 (setq unread-command-events
                       (append unread-command-events (listify-key-sequence keys))))))

;;; install / uninstall

(defun card-safety-install ()
  "Install the guard: bounded-prompt advice + lifeboat hooks + shadow hooks.
Idempotent: a second call (e.g. a reload) changes nothing."
  (interactive)
  (unless card-safety-guard-active
    (advice-add 'yes-or-no-p :around #'card-safety--yes-or-no-advice)
    (advice-add 'ask-user-about-supersession-threat :around #'card-safety--aus-advice)
    (advice-add 'read-multiple-choice :around #'card-safety--rmc-advice)
    (advice-add 'basic-save-buffer :around #'card-safety--save-context)
    (add-hook 'before-revert-hook #'card-safety--before-revert)
    (add-hook 'kill-buffer-query-functions #'card-safety--kill-query)
    (add-hook 'find-file-hook #'card-safety--shadow-on-visit)
    (add-hook 'after-save-hook #'card-safety--shadow-on-save)
    (setq card-safety-guard-active t)
    (card-safety--trace "install version=%s" card-safety-version)))

(defun card-safety-uninstall ()
  "Remove the guard (advice + hooks)."
  (interactive)
  (advice-remove 'yes-or-no-p #'card-safety--yes-or-no-advice)
  (advice-remove 'ask-user-about-supersession-threat #'card-safety--aus-advice)
  (advice-remove 'read-multiple-choice #'card-safety--rmc-advice)
  (advice-remove 'basic-save-buffer #'card-safety--save-context)
  (remove-hook 'before-revert-hook #'card-safety--before-revert)
  (remove-hook 'kill-buffer-query-functions #'card-safety--kill-query)
  (remove-hook 'find-file-hook #'card-safety--shadow-on-visit)
  (remove-hook 'after-save-hook #'card-safety--shadow-on-save)
  (setq card-safety-guard-active nil)
  (card-safety--trace "uninstall"))

(card-safety-install)  ; self-install on load (idempotent)

(provide 'card-safety)
;;; card-safety.el ends here
