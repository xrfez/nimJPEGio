# A minimal container for building and testing nimJPEGio

CI builds the image in this folder and runs the test suite in it. For optional editor setup,
copy these files to the location your editor expects.

- `Dockerfile`: Ubuntu 24.04, gcc and clang, and Nim 2.4.2 (the version CI uses) with atlas, nimble
  and nph, the formatter.
- `devcontainer.json`: opens the repository in that container (VS Code, Cursor, or any editor
  that reads devcontainer files) and fetches the dependencies.

## With an editor that supports dev containers

1. Copy this folder to `.devcontainer/` at the repository's root:
   `cp -r contrib/devcontainer .devcontainer`
2. Open the repository and choose "Reopen in Container".

## With Docker alone

    docker build -t nimjpegio-dev contrib/devcontainer
    docker run --rm -it -v "$PWD":/src -w /src nimjpegio-dev bash
    nim depsSync                # the dependencies, at the commits atlas.lock names

On Linux, if `id -u` differs from 1000, build with `--build-arg USER_UID=$(id -u) --build-arg USER_GID=$(id -g)`
so the container user can write to the mounted checkout.

## Inside the container

    nim test                    # the test suite
    nim test tjpegsegments      # one test file
    nim asan                    # under AddressSanitizer (clang)
    nim fmt                     # format every file
    nim docs                    # the HTML documentation

The `zig*` commands and `nim winRelease` require a separate Zig installation.
