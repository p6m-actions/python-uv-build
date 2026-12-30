-- Proofs for scripts/uv-build.sh and the steps in action.yml that run it.
--
-- Each proof runs one phase of the script in a scratch project with a fake `uv` first on PATH;
-- PATH is otherwise only the system directories, so the script sees no real toolchain. The fake
-- records each call (its working directory and arguments) and exits 0, unless:
--   FAKE_FAIL       a space-separated list of first arguments, joined by "-", that exit 1
--                   (e.g. "sync run-ruff" fails `uv sync` and `uv run ruff ...`)
--   FAKE_NO_PYTEST  "true": `uv run pytest --version` exits 1, as when pytest isn't installed
--
-- BUILD_SCRIPT points the suite at another copy of the script (to see a proof go red against a
-- broken version).

local SCRIPT = os.getenv("BUILD_SCRIPT") or (prova.root .. "/scripts/uv-build.sh")
local D = "docs/design/build.md#"

local FAKE = [=[#!/usr/bin/env bash
( IFS=$'\037'; printf '%s\037%s\n' "$PWD" "$*" ) >> "$FAKE_LOG"
key="$1"; [ -n "${2:-}" ] && [ "$1" = "run" ] && key="$1-$2"
if [ "${FAKE_NO_PYTEST:-}" = "true" ] && [ "$1 $2" = "run pytest" ] && [ "${3:-}" = "--version" ]; then
  echo "error: Failed to spawn: pytest" >&2; exit 1
fi
for f in ${FAKE_FAIL:-}; do
  [ "$f" = "$key" ] && { echo "fake uv: $key fails" >&2; exit 1; }
done
exit 0
]=]

local function lines(s)
  local out = {}
  for l in (s or ""):gmatch("[^\n]+") do out[#out + 1] = l end
  return out
end

local function split(s, sep)
  local out = {}
  for field in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = field end
  return out
end

-- A scratch project with the fake uv on PATH. opts.pyproject: its pyproject.toml (nil: none).
local function world(t, opts)
  opts = opts or {}
  local root = t:tempdir(opts.name or "world")
  local w = { root = root, repo = root .. "/repo", bin = root .. "/bin", log = root .. "/uv.log" }
  fs.mkdir(w.repo)
  fs.mkdir(w.bin)
  fs.write(w.bin .. "/uv", FAKE)
  shell.run({ "chmod", "+x", w.bin .. "/uv" }, { check = true })
  fs.write(w.log, "")
  if opts.pyproject then fs.write(w.repo .. "/pyproject.toml", opts.pyproject) end

  function w.file(path, body)
    local dir = path:match("^(.*)/[^/]+$")
    if dir then shell.run({ "mkdir", "-p", w.repo .. "/" .. dir }, { check = true }) end
    fs.write(w.repo .. "/" .. path, body or "")
  end

  -- Run one phase. env: INPUT_* and FAKE_* overrides.
  function w.run(phase, env)
    local e = { PATH = w.bin .. ":/usr/bin:/bin", FAKE_LOG = w.log }
    for k, v in pairs(env or {}) do e[k] = v end
    local r = shell.run({ "bash", SCRIPT, phase }, { cwd = w.repo, env = e, merge_stderr = true, timeout = "30s" })
    return { code = r.code, log = r.stdout or "" }
  end

  -- Every uv command so far, as "ARGS" (or "DIR: ARGS" with dirs = true, DIR relative to repo).
  function w.calls(dirs)
    local out = {}
    for _, l in ipairs(lines(fs.read(w.log))) do
      local f = split(l, "\31")
      local args = table.concat(f, " ", 2)
      if dirs then
        -- Relative to the repo; matched on its tail, since the fake sees a symlink-resolved $PWD.
        local dir = f[1]:match("/repo/?(.*)$") or f[1]
        out[#out + 1] = (dir == "" and "." or dir) .. ": " .. args
      else
        out[#out + 1] = args
      end
    end
    return out
  end

  function w.joined() return table.concat(w.calls(), " | ") end

  return w
end

local function opts(covers)
  return { requires = { "bash" }, covers = covers }
end

local RUFF = "[project]\nname = \"demo\"\n\n[tool.ruff]\nline-length = 100\n"
local PLAIN = "[project]\nname = \"demo\"\n"
local PYTEST_CFG = "[project]\nname = \"demo\"\n\n[tool.pytest.ini_options]\naddopts = \"-q\"\n"

-- ── the steps ────────────────────────────────────────────────────────────────────────────────

prova.test("action.yml runs each step, in order, under its condition", opts({ D .. "steps-wired" }), function(t)
  local action = fs.read(prova.root .. "/action.yml")
  local names = {}
  for name in action:gmatch("\n    %- name: ([^\n]+)") do names[#names + 1] = name end
  t:expect(table.concat(names, " | ")):equals("Set Python Options | Sync dependencies | Lint | Test | " ..
    "Archive code coverage results | Build | List Built Packages")
  local order = {}
  for phase in action:gmatch('scripts/uv%-build%.sh" ([%a%-]+)') do order[#order + 1] = phase end
  t:expect(table.concat(order, " ")):equals("python-options sync lint test build list")
  for run in action:gmatch("run: ([^\n]+)") do
    t:expect(run, "a run line interpolates an expression"):never():contains("${{")
  end
  t:expect(action, "no multi-line run block"):never():contains("run: |")

  local function block(name)
    local s = action:find("    %- name: " .. name:gsub("%p", "%%%0") .. "\n")
    local e = action:find("\n    %- name:", s + 1) or #action
    return action:sub(s, e)
  end
  t:expect(block("Set Python Options")):contains("if: inputs.python-options != ''")
  t:expect(block("Set Python Options")):contains("INPUT_PYTHON_OPTIONS: ${{ inputs.python-options }}")
  t:expect(block("Sync dependencies")):never():contains("if:")
  t:expect(block("Lint")):contains("if: inputs.run-lint == 'true'")
  t:expect(block("Lint")):contains("INPUT_LINT_COMMAND: ${{ inputs.lint-command }}")
  t:expect(block("Lint")):contains("INPUT_LINT_ARGS: ${{ inputs.lint-args }}")
  t:expect(block("Test")):contains("if: inputs.run-test == 'true'")
  t:expect(block("Test")):contains("INPUT_TEST_COMMAND: ${{ inputs.test-command }}")
  t:expect(block("Test")):contains("INPUT_TEST_ARGS: ${{ inputs.test-args }}")
  t:expect(block("Archive code coverage results")):contains("if: inputs.archive-coverage == 'true' && inputs.run-test == 'true'")
  t:expect(block("Archive code coverage results")):contains("name: test-coverage-report\n        path: ${{ inputs.coverage-path }}")
  t:expect(block("Build")):contains("if: inputs.run-build == 'true'")
  t:expect(block("Build")):contains("INPUT_BUILD_COMMAND: ${{ inputs.build-command }}")
  t:expect(block("Build")):contains("INPUT_BUILD_ARGS: ${{ inputs.build-args }}")
  t:expect(block("List Built Packages")):contains("if: inputs.run-build == 'true' && success()")
end)

-- ── commands are shell text ──────────────────────────────────────────────────────────────────

prova.test("a command line with && and quoted args runs as written", opts({ D .. "commands-are-shell" }), function(t)
  local w = world(t)
  w.file("src/.keep")
  local r = w.run("test", { INPUT_TEST_COMMAND = "cd src && uv run tox", INPUT_TEST_ARGS = "-e 'py 312' --flag" })
  t:expect(r.code, r.log):equals(0)
  local calls = w.calls(true)
  t:expect(#calls):equals(1)
  t:expect(calls[1]):equals("src: run tox -e py 312 --flag")
  local f = split(lines(fs.read(w.log))[1], "\31")
  t:expect(f[5], "the quoted argument stays one argument"):equals("py 312")
end)

prova.test("the Running command line shows the command as given", opts({ D .. "commands-are-shell" }), function(t)
  local w = world(t, { pyproject = PLAIN })
  local r = w.run("build", { INPUT_BUILD_COMMAND = "uv build", INPUT_BUILD_ARGS = "--out-dir \"$HOME/x\"" })
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):contains("Running command: uv build --out-dir \"$HOME/x\"\n")
end)

-- ── sync ─────────────────────────────────────────────────────────────────────────────────────

prova.test("uv sync runs, inside a log group", opts({ D .. "sync" }), function(t)
  local w = world(t)
  local r = w.run("sync", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(w.joined()):equals("sync")
  t:expect(r.log):equals("::group::Syncing Dependencies\n::endgroup::\n")
end)

prova.test("a failing sync fails the step", opts({ D .. "sync" }), function(t)
  local w = world(t)
  local r = w.run("sync", { FAKE_FAIL = "sync" })
  t:expect(r.code):equals(1)
  t:expect(r.log):never():contains("::endgroup::")
end)

-- ── lint ─────────────────────────────────────────────────────────────────────────────────────

prova.test("the default lint command, with lint-args after it", opts({ D .. "lint-runs" }), function(t)
  local w = world(t, { pyproject = RUFF })
  local r = w.run("lint", { INPUT_LINT_ARGS = "--output-format github src" })
  t:expect(r.code, r.log):equals(0)
  t:expect(w.joined()):equals("run ruff check --output-format github src")
  t:expect(r.log):contains("Running command: uv run ruff check --output-format github src")
end)

prova.test("a failing lint fails the step with an error", opts({ D .. "lint-runs" }), function(t)
  local w = world(t, { pyproject = RUFF })
  local r = w.run("lint", { FAKE_FAIL = "run-ruff" })
  t:expect(r.code):equals(1)
  t:expect(r.log):contains("::error::Linting failed. Please check the logs above for errors.")
end)

prova.test("ruff with a pyproject.toml lacking [tool.ruff] is skipped", opts({ D .. "lint-ruff-needs-config" }), function(t)
  local w = world(t, { pyproject = PLAIN .. "\n[tool.ruff.lint]\nselect = [\"E\"]\n" })
  local r = w.run("lint", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(w.joined(), "ruff ran"):equals("")
  t:expect(r.log):contains("No ruff configuration found in pyproject.toml. Skipping linting.")
end)

prova.test("ruff without a pyproject.toml, and a non-ruff linter, always lint", opts({ D .. "lint-ruff-needs-config" }), function(t)
  local w = world(t)
  t:expect(w.run("lint", {}).code):equals(0)
  t:expect(w.joined()):equals("run ruff check")
  local w2 = world(t, { name = "flake8", pyproject = PLAIN })
  t:expect(w2.run("lint", { INPUT_LINT_COMMAND = "uv run flake8" }).code):equals(0)
  t:expect(w2.joined()):equals("run flake8")
end)

-- ── test ─────────────────────────────────────────────────────────────────────────────────────

prova.test("the default test command, verified, then run with test-args", opts({ D .. "test-runs", D .. "pytest-verified" }), function(t)
  local w = world(t, { pyproject = PYTEST_CFG })
  local r = w.run("test", { INPUT_TEST_ARGS = "-x tests" })
  t:expect(r.code, r.log):equals(0)
  t:expect(w.joined()):equals("run pytest --version | run pytest -x tests")
  t:expect(r.log):contains("Test discovery: [tool.pytest*] section in pyproject.toml")
end)

prova.test("failing tests fail the step with an error", opts({ D .. "test-runs" }), function(t)
  local w = world(t)
  local r = w.run("test", { FAKE_FAIL = "run-pytest" })
  t:expect(r.code):equals(1)
  t:expect(r.log):contains("::error::Tests failed. Please check the logs above for errors.")
end)

prova.test("pytest with no project tests is skipped, whatever .venv holds", opts({ D .. "test-discovery" }), function(t)
  local w = world(t, { pyproject = PLAIN })
  for _, d in ipairs({ ".venv/lib/site-packages/dep", "venv/x", ".git/x", "node_modules/x", "pkg.egg-info",
    ".tox/x", ".mypy_cache/x", "__pycache__", "build/lib", "dist" }) do
    w.file(d .. "/test_dep.py")
    w.file(d .. "/dep_test.py")
  end
  w.file("src/demo/main.py")
  local r = w.run("test", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(w.joined(), "pytest ran"):equals("")
  t:expect(r.log):contains("No pytest configuration or project test files found. Skipping tests.")
end)

prova.test("a project test file, or a [tool.pytest*] line, means tests run", opts({ D .. "test-discovery" }), function(t)
  local cases = { { "tests/test_app.py", PLAIN }, { "src/app_test.py", PLAIN },
    { nil, "[project]\nname = \"demo\"\n\n[tool.pytest]\n" } }
  for i, c in ipairs(cases) do
    local w = world(t, { name = "case" .. i, pyproject = c[2] })
    if c[1] then w.file(c[1]) end
    local r = w.run("test", {})
    t:expect(r.code, r.log):equals(0)
    t:expect(w.joined(), tostring(c[1])):equals("run pytest --version | run pytest")
    if c[1] then t:expect(r.log):contains("Test discovery: found ./" .. c[1]) end
  end
  -- [tool.pytest must start the line: an indented or commented mention is not a section.
  local w = world(t, { name = "indented", pyproject = PLAIN .. "# [tool.pytest.ini_options]\n" })
  w.run("test", {})
  t:expect(w.joined()):equals("")
end)

prova.test("no pyproject.toml, or a non-pytest runner: tests always run", opts({ D .. "test-discovery" }), function(t)
  local w = world(t)
  t:expect(w.run("test", {}).code):equals(0)
  t:expect(w.joined(), "no --version check, no discovery"):equals("run pytest")
  local w2 = world(t, { name = "unittest", pyproject = PLAIN })
  t:expect(w2.run("test", { INPUT_TEST_COMMAND = "uv run python -m unittest" }).code):equals(0)
  t:expect(w2.joined()):equals("run python -m unittest")
end)

prova.test("pytest not installed: the step says so and runs no tests", opts({ D .. "pytest-verified" }), function(t)
  local w = world(t, { pyproject = PLAIN })
  w.file("tests/test_app.py")
  local r = w.run("test", { FAKE_NO_PYTEST = "true" })
  t:expect(r.code):equals(1)
  t:expect(r.log):contains("::error::Tests were requested but pytest is not installed in this project. " ..
    "Add it as a dev dependency (uv add --dev pytest), or set run-test: \"false\" on this action.")
  t:expect(r.log, "the check's own output is hidden"):never():contains("Failed to spawn")
  t:expect(w.joined()):equals("run pytest --version")
end)

-- ── build ────────────────────────────────────────────────────────────────────────────────────

prova.test("the default build command, with build-args after it", opts({ D .. "build-runs" }), function(t)
  local w = world(t, { pyproject = PLAIN })
  local r = w.run("build", { INPUT_BUILD_ARGS = "--wheel" })
  t:expect(r.code, r.log):equals(0)
  t:expect(w.joined()):equals("build --wheel")
end)

prova.test("a failing build fails the step; no pyproject.toml skips it", opts({ D .. "build-runs" }), function(t)
  local w = world(t, { pyproject = PLAIN })
  local r = w.run("build", { FAKE_FAIL = "build" })
  t:expect(r.code):equals(1)
  t:expect(r.log):contains("::error::Build failed. Please check the logs above for errors.")
  local w2 = world(t, { name = "nopyproject" })
  local r2 = w2.run("build", {})
  t:expect(r2.code, r2.log):equals(0)
  t:expect(w2.joined()):equals("")
  t:expect(r2.log):contains("No pyproject.toml found. Skipping build.")
end)

prova.test("the listing shows dist/, or says there is none", opts({ D .. "list-dist" }), function(t)
  local w = world(t)
  local r = w.run("list", {})
  t:expect(r.code, r.log):equals(0)
  t:expect(r.log):equals("::group::Built Packages\nNo dist directory found\n::endgroup::\n")
  w.file("dist/demo-1.0.0-py3-none-any.whl", "wheel")
  local r2 = w.run("list", {})
  t:expect(r2.code, r2.log):equals(0)
  t:expect(r2.log):contains("Built packages in dist/:\n")
  t:expect(r2.log):contains("demo-1.0.0-py3-none-any.whl")
  t:expect(#w.calls(), "listing runs no uv"):equals(0)
end)
