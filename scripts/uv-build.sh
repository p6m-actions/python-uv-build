#!/usr/bin/env bash
# The logic of p6m-actions/python-uv-build, one phase per invocation:
#
#   uv-build.sh python-options | sync | lint | test | build | list
#
# action.yml runs each phase as its own step. Inputs arrive as INPUT_* environment variables:
#
#   INPUT_PYTHON_OPTIONS  exported as PYTHONPATH by the python-options phase
#   INPUT_LINT_COMMAND    lint command (default "uv run ruff check")
#   INPUT_LINT_ARGS       extra arguments for the lint command
#   INPUT_TEST_COMMAND    test command (default "uv run pytest")
#   INPUT_TEST_ARGS       extra arguments for the test command
#   INPUT_BUILD_COMMAND   build command (default "uv build")
#   INPUT_BUILD_ARGS      extra arguments for the build command
#
# The *-command and *-args inputs are shell text by design: the action has always run them as
# written (`cd src && uv run pytest` works). Each line that runs one is `eval`ed whole, the input
# spliced into the same text the inline step used to expand, so `&&`, `;` and `||` in an input bind
# exactly as they did. Every other use of an input (the "Running command" message, the checks for
# `ruff` and `pytest`) treats it as data. The specification is docs/design/build.md.
set -eo pipefail

python_options="${INPUT_PYTHON_OPTIONS-}"
lint_command="${INPUT_LINT_COMMAND-uv run ruff check}"
lint_args="${INPUT_LINT_ARGS-}"
test_command="${INPUT_TEST_COMMAND-uv run pytest}"
test_args="${INPUT_TEST_ARGS-}"
build_command="${INPUT_BUILD_COMMAND-uv build}"
build_args="${INPUT_BUILD_ARGS-}"

phase="${1:-}"

case "$phase" in
  python-options)
    export PYTHONPATH="$python_options"
    ;;

  sync)
    echo "::group::Syncing Dependencies"
    uv sync
    echo "::endgroup::"
    ;;

  lint)
    echo "::group::Running Lint"
    echo "Running command: $lint_command $lint_args"

    # Check if pyproject.toml exists and has tool.ruff section for ruff commands
    if [[ "$lint_command" == *"ruff"* ]] && [ -f "pyproject.toml" ]; then
      if grep -q "\[tool\.ruff\]" pyproject.toml; then
        eval "$lint_command $lint_args "'|| {
          echo "::error::Linting failed. Please check the logs above for errors."
          exit 1
        }'
      else
        echo "No ruff configuration found in pyproject.toml. Skipping linting."
      fi
    else
      eval "$lint_command $lint_args "'|| {
        echo "::error::Linting failed. Please check the logs above for errors."
        exit 1
      }'
    fi
    echo "::endgroup::"
    ;;

  test)
    echo "::group::Running Tests"
    echo "Running command: $test_command $test_args"

    # Only the PROJECT's own tests count. The search prunes .venv and friends
    # because dependencies ship their own test_*.py files: an unscoped
    # `find .` runs after `uv sync` has populated site-packages, so it
    # reports "this app has tests" for an app with none, and the run then
    # fails on `Failed to spawn: pytest` -- a tool nothing declared.
    #
    # The pyproject check matches `[tool.pytest` unanchored-right because
    # the conventional section is `[tool.pytest.ini_options]`; the previous
    # `\[tool\.pytest\]` matched only the bare form almost nobody writes.
    if [[ "$test_command" == *"pytest"* ]] && [ -f "pyproject.toml" ]; then
      HAS_PYTEST_CFG=false
      grep -q "^\[tool\.pytest" pyproject.toml && HAS_PYTEST_CFG=true

      FOUND_TEST="$(find . \
        \( -name .venv -o -name venv -o -name .git -o -name node_modules \
           -o -name '*.egg-info' -o -name .tox -o -name .mypy_cache \
           -o -name __pycache__ -o -name build -o -name dist \) -prune -o \
        \( -name 'test_*.py' -o -name '*_test.py' \) -print -quit)"

      if [ "$HAS_PYTEST_CFG" = true ] || [ -n "$FOUND_TEST" ]; then
        if [ -n "$FOUND_TEST" ]; then
          echo "Test discovery: found $FOUND_TEST"
        else
          echo "Test discovery: [tool.pytest*] section in pyproject.toml"
        fi

        # Verified before spawning so a missing test dependency reports
        # itself rather than surfacing as "Tests failed" with no test run.
        if eval "! $test_command --version >/dev/null 2>&1"; then
          echo "::error::Tests were requested but pytest is not installed in this project. Add it as a dev dependency (uv add --dev pytest), or set run-test: \"false\" on this action."
          exit 1
        fi

        eval "$test_command $test_args "'|| {
          echo "::error::Tests failed. Please check the logs above for errors."
          exit 1
        }'
      else
        echo "No pytest configuration or project test files found. Skipping tests."
      fi
    else
      eval "$test_command $test_args "'|| {
        echo "::error::Tests failed. Please check the logs above for errors."
        exit 1
      }'
    fi
    echo "::endgroup::"
    ;;

  build)
    echo "::group::Running Build"
    echo "Running command: $build_command $build_args"

    # Check if pyproject.toml exists for build commands
    if [ -f "pyproject.toml" ]; then
      eval "$build_command $build_args "'|| {
        echo "::error::Build failed. Please check the logs above for errors."
        exit 1
      }'
    else
      echo "No pyproject.toml found. Skipping build."
    fi
    echo "::endgroup::"
    ;;

  list)
    echo "::group::Built Packages"
    if [ -d "dist" ]; then
      echo "Built packages in dist/:"
      ls -la dist/
    else
      echo "No dist directory found"
    fi
    echo "::endgroup::"
    ;;

  *)
    echo "usage: uv-build.sh python-options | sync | lint | test | build | list" >&2
    exit 2
    ;;
esac
