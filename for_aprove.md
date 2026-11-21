# Working on AProVE with dernvim (no Eclipse)

The AProVE wiki describes setting up Eclipse or IntelliJ. Neither is needed.
This file lists what you have to do instead so that dernvim (jdtls + nvim-jdtls)
gives you the same results.

Paths below assume this layout:

```
~/dev/aprove_project/
├── .envrc                  # "use flake ./flake" (direnv)
├── flake/flake.nix         # dev shell: jdk25, ant, z3, minisat, yices, aprove-run
└── aprove-open-source/     # upstream checkout
```

---

## 1. What you can skip from the wiki

| Wiki step | Needed? | Why |
| --- | --- | --- |
| Install Eclipse | **No** | `build-aprove.xml` calls plain `javac` with the jars in `lib/`. Nothing in `src/` imports `org.eclipse.*`. The one Eclipse-related jar (`org.osgi.core-6.0.0.jar`) is already in `lib/`. |
| "IntelliJ needs Eclipse libraries" | **No** | Outdated; see the row above. |
| Import Eclipse project / set compliance 25 | **No** | jdtls reads `.project`, `.classpath` and `.settings/` by itself. Compliance 25 is already in `.settings/org.eclipse.jdt.core.prefs`. |
| Import `eclipsePreferences/preferences.epf` | **Replaced** by section 3 | Has the formatter and the extra compiler warnings. jdtls can load them from a `.prefs` file. |
| Ant builder inside Eclipse, `eclipse.ini` RAM, "Build Automatically" | **No** | You run Ant from the terminal. jdtls builds incrementally on its own. |
| Eclipse plug-in pages | **No** | Unrelated to developing AProVE. |
| Run ant `initialSetup` | **Yes** | See section 2. |
| Install SAT/SMT solvers | **Yes**, already done | `flake/flake.nix` provides z3, minisat, yices. |

---

## 2. One-time setup in the AProVE checkout

Run this inside the dev shell (direnv does it on `cd`, otherwise `nix develop ./flake`):

```sh
cd ~/dev/aprove_project/aprove-open-source
ant -f build-aprove.xml initialSetup
```

This creates:

- `src/aprove/GlobalSettings.java`: git-ignored, compile-time feature flags. If the
  build starts failing after a pull, the template may have gained a new flag that
  you need to copy over.
- `gen/`: parsers generated from the grammars. **jdtls shows hundreds of unresolved
  symbols until this exists.** If you opened Neovim before running it, run
  `<leader>ju` (update project config) or `:JdtRestart` afterwards.

After a pull or branch switch that touches grammars: `ant -f build-aprove.xml regenerateGrammars`.

Build / run from the terminal:

```sh
aprove-run -m wst -p plain -t 60 examples/TRS_Standard/#4.16.ari   # ant build + run (from flake/)
aprove-quick-run ...                                               # run without rebuilding
ant -f build-aprove.xml dist                                       # dist/lib/aprove.jar
```

---

## 3. Get the project's formatter + compiler settings into jdtls

`eclipsePreferences/preferences.epf` is an Eclipse preference export. Its
`/instance/org.eclipse.jdt.core/...` lines are already in `.prefs` (Java
properties) syntax, which jdtls loads via the `java.settings.url` setting. jdtls
uses the same JDT formatter as Eclipse, so the output is identical.

Generate the file **outside the upstream repo** so it never gets committed:

```sh
cd ~/dev/aprove_project/aprove-open-source
mkdir -p ../jdtls
grep '^/instance/org.eclipse.jdt.core/' eclipsePreferences/preferences.epf \
  | sed 's|^/instance/org.eclipse.jdt.core/||' \
  | grep -vE '^org\.eclipse\.jdt\.core\.compiler\.(compliance|source|codegen\.targetPlatform)=' \
  > ../jdtls/aprove.prefs
```

This gives about 430 keys: about 400 `formatter.*` and about 23 `compiler.problem.*` (e.g.
`missingHashCodeMethod=error`, `staticAccessReceiver=error`, which `javac`/Ant never
report).

Why the `grep -v`: the `.epf` still says compliance/source **17**, while the project
(`.settings/`, `build-aprove.xml`) uses **25**. Those three keys are dropped so they
can't override the project's settings.

Regenerate the file whenever `eclipsePreferences/preferences.epf` changes upstream.

### Which formatter settings are the "real" ones?

The `.epf` holds two different copies of the formatter settings:

1. the active `org.eclipse.jdt.core.formatter.*` keys (what Eclipse actually
   formats with after import): `lineSplit=160`, comment formatting off, `@formatter:off` tags on
2. an embedded profile XML "AProVE 2026" under `org.eclipse.jdt.ui.formatterprofiles`:
   `lineSplit=120`, comment formatting on, about 50 settings differ

The command above uses **(1)**. Code committed since the `.epf` was added fits it
(lines over 120 chars are common, lines over 160 are rare). If formatting ever looks off
compared to your colleagues' Eclipse output, ask which one they mean.

---

## 4. Changes to dernvim

### 4a. Register a JavaSE-25 runtime (`flake.nix`)

`.classpath` asks for the `JavaSE-25` execution environment, but `lua/lang/java.lua`
only registers `JavaSE-17` (as default). jdtls usually falls back to the JDK 25 it
runs on, but registering it explicitly avoids "unbound JRE" problems. In `wrapProgram`:

```nix
--set DERNVIM_JDK25 ${pkgs.jdk25}/lib/openjdk \
```

### 4b. `lua/lang/java.lua`

Below the existing `DERNVIM_JDK17` line:

```lua
if vim.env.DERNVIM_JDK25 then table.insert(runtimes, { name = 'JavaSE-25', path = vim.env.DERNVIM_JDK25 }) end
```

Above the autocmd:

```lua
-- Projects whose Eclipse preferences were exported to a jdtls .prefs file (formatter + compiler warnings).
local project_prefs = {
  { marker = 'build-aprove.xml', prefs = vim.fn.expand '~/dev/aprove_project/jdtls/aprove.prefs' },
}
local function prefs_for(root)
  for _, p in ipairs(project_prefs) do
    if vim.uv.fs_stat(root .. '/' .. p.marker) and vim.uv.fs_stat(p.prefs) then return p.prefs end
  end
end
```

Inside the callback, use it in `settings.java` and give jdtls more heap (AProVE is
big; the wrapper's default is `-Xmx1G`):

```lua
local is_aprove = vim.uv.fs_stat(root .. '/build-aprove.xml') ~= nil
local cmd = { 'jdtls', '-data', workspace }
if is_aprove then table.insert(cmd, 2, '--jvm-arg=-Xmx4G') end

require('jdtls').start_or_attach({
  cmd = cmd,
  -- ...
  settings = {
    java = {
      settings = { url = prefs_for(root) },   -- nil for other projects
      -- ... existing keys ...
    },
  },
}, ...)
```

The root resolves to `aprove-open-source/` (it has `.git` and `.project`), so the
marker check works.

**After changing settings, wipe the jdtls workspace once** so it re-imports with them:

```sh
rm -rf ~/.cache/nvim/jdtls/aprove-open-source-*
```

---

## 5. Formatting workflow

- Format-on-save is already **off** for Java in `lua/plugins/format.lua`. Keep it that way.
  Much of AProVE was never run through this formatter, so formatting whole files
  produces large diffs that bury your actual change in a PR.
- Format **only what you touched**: select it visually and press `<leader>f` (conform
  passes the visual range to jdtls). Use whole-buffer `<leader>f` only for new files.
- To check the settings work: in a scratch file, write a line longer than 120 but shorter than 160
  chars and format it. It should **not** wrap.

---

## 6. Expected noise / known quirks

- **`Unbound classpath container: 'org.eclipse.pde.core.requiredPlugins'`**: jdtls has
  no Eclipse plugin-development (PDE) support. The entry is only there for the Eclipse plug-in build, so this
  error is harmless. Don't edit `.classpath` (it's tracked).
- jdtls may write `__CREATED_BY_JAVA_LANGUAGE_SERVER__` / extra files into `.settings/`.
  Check `git status` before committing and don't commit those.
- `build/` (Ant) and `buildEcl/` (Eclipse output dir in `.classpath`) are both
  git-ignored. jdtls writes to `buildEcl/`. That's fine.
- Native libs: Z3 needs `lib/libz3*.so` plus libstdc++. The dev shell sets
  `LD_LIBRARY_PATH`. **Start nvim from inside the dev shell** (direnv) so debug/test
  runs launched via nvim-dap inherit it. Otherwise also add `-Djava.library.path=lib`
  as a VM arg.

---

## 7. Debugging `aprove.Main` from Neovim (optional)

`:DapNew` / `<F5>` lists the main classes. Pick `aprove.Main` and give it args like
`-m wst -p plain -t 60 examples/TRS_Standard/#4.16.ari`. The working directory must be
`aprove-open-source/` (relative example paths, `lib/`). For repeated runs, add a
`dap.configurations.java` entry with `mainClass = 'aprove.Main'`, `args`, `cwd` and
`vmArgs = '-Djava.library.path=lib'`.

---

## Checklist

- [ ] `ant -f build-aprove.xml initialSetup`
- [ ] generate `~/dev/aprove_project/jdtls/aprove.prefs` (section 3)
- [ ] dernvim: `DERNVIM_JDK25`, JavaSE-25 runtime, `java.settings.url`, `-Xmx4G` (section 4)
- [ ] rebuild dernvim, wipe `~/.cache/nvim/jdtls/aprove-open-source-*`
- [ ] open a file under `src/aprove/` from inside the dev shell. Expect only the PDE error.
- [ ] test the formatter with the 120–160-char line check
