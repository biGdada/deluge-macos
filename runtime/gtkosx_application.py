"""Compatibility shim for Deluge's macOS integration.

Deluge 2.x expects the Python 2-era ``gtkosx_application`` module from
gtk-mac-integration.  Modern gtk-mac-integration exposes the same API through
GObject Introspection instead.  This module adapts the GI API to the name and
function Deluge imports, so no changes to Deluge's own source are needed.
"""

import gi

gi.require_version("GtkosxApplication", "1.0")
from gi.repository import GtkosxApplication  # noqa: E402


def gtkosx_application_get():
    """Return the shared GtkosxApplication instance (old API name)."""
    return GtkosxApplication.Application.get()
