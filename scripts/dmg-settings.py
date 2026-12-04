"""Finder layout for the Wii WBFS installer."""
import os

app = os.path.abspath(defines["app"])
format = "UDZO"
filesystem = "HFS+"
files = [(app, "Wii WBFS.app")]
symlinks = {"Applications": "/Applications"}
icon = os.path.join(app, "Contents", "Resources", "WiiWBFSIcon.icns")
background = os.path.abspath(defines["artwork"])
window_rect = ((145, 105), (620, 438))
icon_locations = {"Wii WBFS.app": (166, 205), "Applications": (454, 205)}
icon_size = 96
text_size = 13
arrange_by = None
default_view = "icon-view"
show_status_bar = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_tab_view = False
show_item_info = False
show_icon_preview = False
include_icon_view_settings = True
include_list_view_settings = False
