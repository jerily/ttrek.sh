# Ringing in the new year with ttrek 2.2.0

![A parcel with a red feather rests on the post office counter as fireworks light up the snowy rooftops outside.](images/ttrek-220-new-year.jpg)

Happy New Year, everyone! We wish you a happy, healthy 2027. Thank you
for trying ttrek and sharing your feedback since
[our first public release in November](/blog/2026-11-07-ttrek-100-is-now-public).

We're closing out 2026 with a small maintenance release. In **ttrek 2.2.0**,
`ttrek run` starts commands and named scripts in your current directory.

## Try it with a relative path

Suppose your project has Tcl 9.1 installed and an `app.tcl` file next to
`ttrek.json`. Try this command from the project root.

```sh
ttrek run tclsh9.1 app.tcl
```

In 2.1.0, Tcl looked for `app.tcl` in `ttrek-venv/local`. In 2.2.0, it finds
the file in the project root. If you have a test suite in `tests/all.tcl`,
you can also change into `tests` and run `ttrek run tclsh9.1 all.tcl` there.

The same change applies to the `preInstall` and `postInstall` hooks. They
start where you run `ttrek install`. If a script relied on starting in
`ttrek-venv/local`, use `$PROJECT_INSTALL_DIR` for installed files and
`$PROJECT_HOME` for files at the project root.

## Get ttrek 2.2.0

For a standalone installation, run `ttrek self-update`. If you installed
ttrek with apt, use your usual package update. Run `ttrek version` to check
which version you're using.
