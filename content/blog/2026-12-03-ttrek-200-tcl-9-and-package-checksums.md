# ttrek 2.0.0 brings Tcl 9 and package checksums

![A parcel and its packing slip carry matching feather impressions.](images/ttrek-200-package-checksums.jpg)

Most of ttrek is now written in Tcl 9. You can keep using familiar commands
like `ttrek install` and `ttrek update`. One change you might notice on your
next update is that ttrek can tell when a package's source has changed, even
if its version number stays the same.

## How ttrek picks versions that work together

Suppose two packages in your project need the same library. One needs version
2 or newer, and the other only works with version 2.x. Both can use 2.1, so
ttrek can pick that version even if 3.0 is available.

The Tcl code that plans your install asks a C++ solver to find a set of
versions that satisfies the project's requirements. The standalone ttrek executable
includes Tcl 9.0 and the solver, so you can use it without setting up a Tcl
interpreter yourself.

You can use the same solver in your own tools. The registry has both the
[satdepsolver](/package/satdepsolver) C++ library and its Tcl interface,
[satdepsolver-tcl](/package/satdepsolver-tcl).
Run `ttrek install satdepsolver-tcl` in your project, then load it in Tcl
with `package require satdepsolver-tcl`.

Our C++ solver is a port of [Resolvo](https://github.com/prefix-dev/resolvo).
We're grateful to the Resolvo contributors for the Rust implementation we
built on. For a worked example of how a solver finds compatible versions and
what it does when a choice leads to a dead end, read Adolfo Ochagavía's
[The magic of dependency resolution](https://ochagavia.nl/blog/the-magic-of-dependency-resolution/).

## What gets checked before a build

A recipe tells ttrek how to build a package. It can now include a SHA-256
checksum for each file it downloads. Think of it as a fingerprint of the
file the recipe author used. If a download has a different fingerprint,
ttrek rejects that copy before it can be unpacked or built.

A recipe can also carry a single checksum made from all its download
fingerprints. After a successful install, ttrek records it in the lockfile
and installation manifest. If the registry later lists a different recipe
checksum for the same version, ttrek schedules a rebuild. A package you
installed before checksums were available can also rebuild once to record
its first checksum. To preview those rebuilds before updating, run
`ttrek pretend -strategy latest` in your project.

If you write recipes, `ttrek checksum archive.tar.gz` gives you the value
for that download's `sha256` field. Once you've filled in every download,
`ttrek checksum -recipe ttrek.json` gives you the combined `recipeChecksum`.

## Get ttrek 2.0.0

If you installed the standalone executable, run `ttrek self-update`. If you
installed ttrek with apt, use your usual package updates. Run `ttrek version`
to check which release you're using. New to ttrek? Start with the
[getting started guide](/docs/getting-started).
