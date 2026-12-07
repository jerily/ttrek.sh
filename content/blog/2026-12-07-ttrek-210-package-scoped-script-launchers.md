# ttrek 2.1.0 lets packages ship their own launchers

![A brass winding key sits in the clockwork mechanism packed inside an open parcel.](images/ttrek-210-package-launchers.jpg)

If your app already ships a `bin/start.sh`, its package recipe can now point
straight to that file. With a package-scoped launcher, users can start the app
by name, and the script can find its config files and templates relative to
its own location.

## Give an installed app a start command

Suppose your package is called `my-app` and it installs an executable
`bin/start.sh` inside its versioned package directory. Add this `scripts`
entry to the recipe's `ttrek.json`.

```json
{
  "scripts": {
    "start": {
      "package": "<self>",
      "file": "bin/start.sh"
    }
  }
}
```

Once the package is installed, run its launcher. If your script takes a port
option, pass it after `--`.

```sh
ttrek run -package my-app -script start -- --port 8080
```

Here, `-package my-app` tells ttrek where to find the definition of `start`.
Inside that definition, `"<self>"` tells ttrek where to find the executable.
For version 1.0.0, that would be
`$PROJECT_INSTALL_DIR/lib/my-app1.0.0/bin/start.sh`. ttrek reads the installed
version from the manifest and runs the file in place. When you update the
app, the same command picks up the new version's launcher.

You can use the same definition in a project's own `ttrek.json`. There,
`"<self>"` means the project root, so `ttrek run -script start` runs the
project's copy of `bin/start.sh`. To have that shortcut run the installed
app's launcher instead, set `"package": "my-app"`.

## Two fixes for package updates

After a confirmed, successful `ttrek update`, ttrek removes empty directories
under `ttrek-venv/local/`. That includes old version directories left behind
by earlier updates, even when every package is already up to date. A directory
containing even one hidden file stays in place. Successful installs and
uninstalls also prune empty directories.

When an update rewrites `ttrek.json`, it now preserves the file's final
newline, including whether it uses LF or CRLF. If your file ends at the
closing brace, ttrek keeps it that way too. That keeps an unrelated
end-of-file change out of your dependency diff.

## Get ttrek 2.1.0

For a standalone installation, run `ttrek self-update`. If you installed
ttrek with apt, use your usual package update. Run `ttrek version` to check
your installed version.
