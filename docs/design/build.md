# Build

This document specifies what `python-uv-build` does: the commands it runs to sync, lint, test and
build a uv project, when it skips each, and how a failure ends the step. The logic is
`scripts/uv-build.sh`, one phase per bash step of `action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/build.prova.lua`. The proofs run the script in a scratch project with a fake `uv` first on
`PATH` that records every command and succeeds or fails as the proof asks.

One step is delegated and not proven here: `actions/upload-artifact` uploads `coverage-path` as
`test-coverage-report` when `archive-coverage` and `run-test` are both `true`. Whether ruff, pytest
or the build backend pass on your project is your project's business; these proofs pin down what
the action asks for.

## The steps

<!-- claim: steps-wired -->
`action.yml` runs these steps in order: python-options when `python-options` is set, sync, lint
when `run-lint` is `true`, test when `run-test` is `true`, the coverage upload, build when
`run-build` is `true`, and the package listing when `run-build` is `true` and every step before it
succeeded. Each bash step hands its inputs to `scripts/uv-build.sh` through `INPUT_*` environment
variables; no input is interpolated into a `run` line.

## Commands are shell text

<!-- claim: commands-are-shell -->
`lint-command`, `test-command` and `build-command`, with their `-args`, are run as shell command
lines, as written: `cd src && uv run pytest` changes directory and runs pytest, and an argument may
be quoted. Each is run as `COMMAND ARGS`, separated by one space. The `Running command:` line the
step prints shows them as given, without expanding them.

## Sync

<!-- claim: sync -->
The action runs `uv sync` before linting, testing or building, and a failing sync fails the step.

## Lint

<!-- claim: lint-runs -->
The action runs the lint command, `uv run ruff check` by default, with `lint-args` after it. When it
fails, the step fails with `::error::Linting failed. Please check the logs above for errors.`

<!-- claim: lint-ruff-needs-config -->
When the lint command mentions `ruff` and the project has a `pyproject.toml`, the action lints only
if that file has a `[tool.ruff]` section. Without one it prints
`No ruff configuration found in pyproject.toml. Skipping linting.` and the step succeeds. With no
`pyproject.toml`, or a lint command that doesn't mention `ruff`, it always lints.

## Test

<!-- claim: test-runs -->
The action runs the test command, `uv run pytest` by default, with `test-args` after it. When it
fails, the step fails with `::error::Tests failed. Please check the logs above for errors.`

<!-- claim: test-discovery -->
When the test command mentions `pytest` and the project has a `pyproject.toml`, the action tests
only if the project has tests of its own: a line in `pyproject.toml` starting with `[tool.pytest`
(such as `[tool.pytest.ini_options]`), or a `test_*.py` or `*_test.py` file outside `.venv`,
`venv`, `.git`, `node_modules`, `*.egg-info`, `.tox`, `.mypy_cache`, `__pycache__`, `build` and
`dist`. Without either it prints
`No pytest configuration or project test files found. Skipping tests.` and the step succeeds. With
no `pyproject.toml`, or a test command that doesn't mention `pytest`, it always tests.

<!-- claim: pytest-verified -->
When it does test a project found that way, it first runs `TEST-COMMAND --version`. If that fails,
pytest isn't installed in the project, and the step fails with an error that says so and how to add
it, without running the tests.

## Build

<!-- claim: build-runs -->
When the project has a `pyproject.toml`, the action runs the build command, `uv build` by default,
with `build-args` after it. When it fails, the step fails with
`::error::Build failed. Please check the logs above for errors.` Without a `pyproject.toml` it
prints `No pyproject.toml found. Skipping build.` and the step succeeds.

<!-- claim: list-dist -->
The listing step prints `Built packages in dist/:` and a long listing of `dist/` when that
directory exists, and `No dist directory found` otherwise.

## Known gaps

These describe the action as it is today; they are not guarantees, and changing them is a change of
behaviour for its own pull request.

- `python-options` does nothing. Its step exports `PYTHONPATH` inside its own shell, which exits at
  the end of the step, so no later step sees it.
- The listing step's `success()` adds nothing to `run-build == 'true'`: a composite action stops at
  the first failing step, so the listing never runs after one.
