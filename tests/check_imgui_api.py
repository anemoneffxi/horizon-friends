"""Checks every ImGui call and constant the addon uses against Ashita v4's own
definitions (libs/imgui.lua + the SDK annotations), so a typo or a function the
binding doesn't have is caught without launching the game.

Usage: python3 tests/check_imgui_api.py <path to Ashita repo>
"""
import pathlib
import re
import sys

ashita = pathlib.Path(sys.argv[1])
addon = pathlib.Path(__file__).resolve().parent.parent / "addon" / "friends"
libs = ashita / "addons" / "libs"

defined_funcs = set()
for f in [libs / "annotations" / "SDK" / "IGuiManager.lua"]:
    defined_funcs |= set(re.findall(r"^function IGuiManager\.(\w+)\(", f.read_text(), re.M))
imgui_lua = (libs / "imgui.lua").read_text()
defined_funcs |= set(re.findall(r"^function imgui\.(\w+)\(", imgui_lua, re.M))
defined_consts = set(re.findall(r"^(ImGui\w+|FLT_MAX)\s*=", imgui_lua, re.M))
drawlist_methods = set(re.findall(r"^function ImDrawList:(\w+)\(", (libs / "annotations" / "SDK" / "IGuiManagerTypes.lua").read_text(), re.M))

problems = []
for path in sorted(addon.glob("fl_*.lua")) + [addon / "friends.lua"]:
    src = path.read_text()
    for name in sorted(set(re.findall(r"\bimgui\.(\w+)\s*\(", src))):
        if name not in defined_funcs:
            problems.append(f"{path.name}: imgui.{name} is not in Ashita's binding")
    for name in sorted(set(re.findall(r"\b(ImGui[A-Z]\w+_\w+)\b", src))):
        if name not in defined_consts:
            problems.append(f"{path.name}: {name} is not defined in Ashita's imgui.lua")
    for name in sorted(set(re.findall(r"\bdl:(\w+)\(|GetWindowDrawList\(\):(\w+)\(", src))):
        for n in name:
            if n and n not in drawlist_methods:
                problems.append(f"{path.name}: ImDrawList:{n} is not in Ashita's binding")

if problems:
    print("\n".join(problems))
    sys.exit(1)
print("imgui API check: all functions and constants exist in Ashita's binding")
