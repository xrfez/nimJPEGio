# A minimal container for building and testing nimJPEGio

This folder holds a small, self-contained build environment: what the project's CI uses, and
nothing more. CI builds it and runs the tests in it; to work in it yourself, put it where you need it.

- `Dockerfile`: Ubuntu 24.04 with gcc, clang, Valgrind and Nim 2.4.4 (the version CI uses).
  It includes atlas, nimble and the nph formatter. The formatter runs on x86-64.
  The build gets Nim from nim-lang.org, or from the Nim project's build archive on GitHub
  (nim-lang/nightlies) when that fails, and checks either file against the same SHA-256.
- `devcontainer.json`: opens the repository in that container (VS Code, Cursor, or any editor
  that reads devcontainer files) and fetches the dependencies.

## With an editor that supports dev containers

1. Copy this folder to `.devcontainer/` at the repository's root:
   `cp -r contrib/devcontainer .devcontainer`
2. Open the repository and choose "Reopen in Container".

## With Docker alone

The same on Linux, macOS (Intel and Apple) and Windows (PowerShell):

    docker build -t nimjpegio-dev contrib/devcontainer
    docker run --rm -it -v "${PWD}:/src" -w /src nimjpegio-dev bash
    nim depsSync                # the dependencies, at the commits atlas.lock names

On Linux, when `id -u` does not say 1000, build it with your own numbers, or the container cannot write
into the folder: `docker build --build-arg USER_UID=$(id -u) --build-arg USER_GID=$(id -g) ...`

On Windows the build is quicker with the repository inside WSL than on a Windows drive. The container is Linux on
every system: what runs only on Windows is tested by CI.

## Inside the container

    nim test                    # the test suite
    nim test tjpegsegments      # one test file
    nim testRelease             # as -d:release, then as -d:danger
    nim asan                    # under AddressSanitizer (clang)
    nim count                   # instruction counts; judges this GCC's file (x86-64-v3)
    nim fmt                     # format config.nims and Nim files in src, tests, tools, and bench
    nim docs                    # the HTML documentation

Run the test and format tasks from the checkout root. `nim fmt` requires `nph` (x86-64 only).

Not included: zig (the `zig*` tasks and `nim winRelease` need it).
