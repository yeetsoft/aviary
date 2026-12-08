Seeded-bad roots for `make links-fixture`, each a small tree for
`scripts/check-links.sh` with invented names only. The live check does not read
markdown under a `fixtures` directory, so these dead links fail nothing else.

`seeded/` holds two dead links the check must report: an inline link to
`gone.md`, its text wrapped over two lines, and a reference definition of
`gone-too.md`. Beside them are live links, the targets the check skips (a web
address, a mail address and an anchor), and two things that only look like
links and must *not* be reported: one to `in-a-fence.md` inside a fenced block
and one to `in-a-code-span.md` inside a code span.

`no-links/` holds a web address and an anchor and no relative link, so the
check refuses it: a guard that looked at nothing does not pass.
