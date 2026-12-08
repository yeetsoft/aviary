`sample.yaml` is the self-test fixture for `scripts/list-substitution-tokens.sh`:
every spelling of a substitution token the lister must tell apart, plus the
escaped and bare forms it must not list as one. Invented names only. The
lister runs this file through its own token-extracting function on every
invocation and refuses to run if the names it finds differ from the six it
was built to find - so a grep or sed that cannot read a token the way Flux
does fails loudly instead of listing nothing.
