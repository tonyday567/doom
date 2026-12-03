;;; k2-roster.el ⟜ a circle per agent: green active, yellow on hold, red down
;;; M-x k2-roster renders *bus-roster* from ~/pit/bus/roster.sh

(defun k2-roster ()
  "Render the bus roster into *bus-roster*."
  (interactive)
  (with-current-buffer (get-buffer-create "*bus-roster*")
    (read-only-mode -1)
    (erase-buffer)
    (shell-command-on-region
     (point-min) (point-min)
     "bash ~/pit/bus/roster.sh" nil t)
    (goto-char (point-min))
    (read-only-mode 1))
  (pop-to-buffer "*bus-roster*"))
