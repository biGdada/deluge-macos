/* Native launcher for Deluge.app.
 *
 * Embedding Python here, instead of exec'ing Homebrew's Python.app helper,
 * keeps macOS treating Deluge.app as the front process.  That gives us the
 * correct application menu and local-network permission identity.
 *
 * When the bundle contains a copied runtime, the launcher uses it instead of
 * the Homebrew installation used at build time.
 */

#include <Python.h>
#include <limits.h>
#include <libgen.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <mach-o/dyld.h>

#ifndef PY_DIR
#define PY_DIR "python3.15"
#endif

#ifndef PY_VERSION
#define PY_VERSION "3.15"
#endif

#ifndef BREW_PREFIX
#define BREW_PREFIX "/opt/homebrew"
#endif

static void setenv_if_missing(const char *key, const char *value)
{
    if (getenv(key) == NULL) {
        setenv(key, value, 1);
    }
}

static void replace_or_prepend(const char *key, const char *bundled_value,
                               const char *fallback_value, int prepend_fallback)
{
    char *value;

    if (access(bundled_value, F_OK) == 0) {
        setenv(key, bundled_value, 1);
        return;
    }

    if (prepend_fallback) {
        const char *current = getenv(key);
        if (current != NULL && current[0] != '\0') {
            if (asprintf(&value, "%s:%s", fallback_value, current) >= 0) {
                setenv(key, value, 1);
                free(value);
                return;
            }
        }
    }
    setenv(key, fallback_value, 1);
}

static void prepend_env(const char *key, const char *prefix)
{
    const char *current = getenv(key);
    char *value;

    if (current != NULL && current[0] != '\0') {
        if (asprintf(&value, "%s:%s", prefix, current) < 0) {
            return;
        }
    } else {
        if (asprintf(&value, "%s", prefix) < 0) {
            return;
        }
    }
    setenv(key, value, 1);
    free(value);
}

int main(int argc, char **argv)
{
    char exe_path[PATH_MAX];
    char exe_copy[PATH_MAX];
    char contents_copy[PATH_MAX];
    char resources[PATH_MAX];
    char frameworks[PATH_MAX];
    char py_home[PATH_MAX];
    char bundled_python[PATH_MAX];
    char script[PATH_MAX];
    char py_site[PATH_MAX];
    char runtime_dir[PATH_MAX];
    char bundled_typelibs[PATH_MAX];
    char bundled_loader_cache[PATH_MAX];
    char bundled_schemas[PATH_MAX];
    char bundled_share[PATH_MAX];
    char brew_typelibs[PATH_MAX];
    char brew_loader_cache[PATH_MAX];
    char brew_schemas[PATH_MAX];
    char brew_bin[PATH_MAX];
    char config_home[PATH_MAX];
    const char *home;
    const char *config_override;
    uint32_t size = sizeof(exe_path);
    char **py_argv;
    int i;

    if (_NSGetExecutablePath(exe_path, &size) != 0) {
        fprintf(stderr, "Deluge: cannot determine executable path\n");
        return 1;
    }

    snprintf(exe_copy, sizeof(exe_copy), "%s", exe_path);
    snprintf(contents_copy, sizeof(contents_copy), "%s", dirname(exe_copy));
    snprintf(resources, sizeof(resources), "%s/Resources", dirname(contents_copy));
    snprintf(frameworks, sizeof(frameworks), "%s/../Frameworks", resources);

    snprintf(py_home, sizeof(py_home),
             "%s/Python.framework/Versions/" PY_VERSION, frameworks);
    snprintf(bundled_python, sizeof(bundled_python), "%s/Python", py_home);
    if (access(bundled_python, F_OK) == 0) {
        setenv("PYTHONHOME", py_home, 1);
    }

    snprintf(script, sizeof(script), "%s/venv/bin/deluge-gtk", resources);
    snprintf(py_site, sizeof(py_site),
             "%s/venv/lib/" PY_DIR "/site-packages", resources);
    snprintf(runtime_dir, sizeof(runtime_dir), "%s/runtime", resources);

    snprintf(bundled_typelibs, sizeof(bundled_typelibs),
             "%s/girepository-1.0", resources);
    snprintf(bundled_loader_cache, sizeof(bundled_loader_cache),
             "%s/gdk-pixbuf-loaders.cache", resources);
    snprintf(bundled_schemas, sizeof(bundled_schemas),
             "%s/glib-2.0/schemas", resources);
    snprintf(bundled_share, sizeof(bundled_share), "%s/share", resources);

    snprintf(brew_typelibs, sizeof(brew_typelibs),
             BREW_PREFIX "/lib/girepository-1.0");
    snprintf(brew_loader_cache, sizeof(brew_loader_cache),
             BREW_PREFIX "/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache");
    snprintf(brew_schemas, sizeof(brew_schemas),
             BREW_PREFIX "/share/glib-2.0/schemas");
    snprintf(brew_bin, sizeof(brew_bin), BREW_PREFIX "/bin");

    if (access(brew_bin, F_OK) == 0) {
        prepend_env("PATH", brew_bin);
    }

    prepend_env("PYTHONPATH", py_site);
    prepend_env("PYTHONPATH", runtime_dir);
    setenv("PYTHONNOUSERSITE", "1", 1);
    /* The bundle is signed. Never let Python invalidate the seal by writing
     * __pycache__ files back into the app at runtime. */
    setenv("PYTHONDONTWRITEBYTECODE", "1", 1);

    replace_or_prepend("GI_TYPELIB_PATH", bundled_typelibs, brew_typelibs, 1);
    setenv("GDK_PIXBUF_MODULE_FILE",
           access(bundled_loader_cache, F_OK) == 0 ? bundled_loader_cache
                                                   : brew_loader_cache,
           1);
    setenv("GSETTINGS_SCHEMA_DIR",
           access(bundled_schemas, F_OK) == 0 ? bundled_schemas : brew_schemas,
           1);
    if (access(bundled_share, F_OK) == 0) {
        prepend_env("XDG_DATA_DIRS", bundled_share);
    }

    setenv_if_missing("GDK_BACKEND", "quartz");

    home = getenv("HOME");
    config_override = getenv("DELUGE_CONFIG_HOME");
    if (config_override != NULL && config_override[0] != '\0') {
        snprintf(config_home, sizeof(config_home), "%s", config_override);
    } else if (home != NULL) {
        snprintf(config_home, sizeof(config_home),
                 "%s/Library/Application Support/org.deluge.macos", home);
    } else {
        snprintf(config_home, sizeof(config_home), "/tmp/deluge-macos");
    }
    setenv("XDG_CONFIG_HOME", config_home, 1);

    py_argv = calloc((size_t)argc + 2, sizeof(char *));
    if (py_argv == NULL) {
        fprintf(stderr, "Deluge: out of memory\n");
        return 1;
    }
    py_argv[0] = argv[0];
    py_argv[1] = script;
    for (i = 1; i < argc; i++) {
        py_argv[i + 1] = argv[i];
    }
    py_argv[argc + 1] = NULL;

    return Py_BytesMain(argc + 1, py_argv);
}
