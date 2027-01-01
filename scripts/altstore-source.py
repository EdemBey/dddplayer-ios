"""Prints the source SideStore and AltStore read new versions from, for one IPA: altstore-source.py <ipa> <version>
The player reads it too (Updates.swift). The release holds it as apps.json: .../releases/latest/download/apps.json"""
import datetime, json, os, plistlib, re, subprocess, sys

ipa, version = sys.argv[1:]
repo = "https://github.com/EdemBey/dddplayer-ios"
icon = "https://raw.githubusercontent.com/EdemBey/dddplayer-ios/main/DDDPlayer/Assets.xcassets/AppIcon.appiconset/icon.png"
project = open("DDDPlayer.xcodeproj/project.pbxproj").read()
info = plistlib.load(open("DDDPlayer/Info.plist", "rb"))
about = "Video player with torrents, network folders and the built-in Lampa."
# The commit that made this version: others may follow it before the release
changes = subprocess.run(["git", "log", "-1", "--format=%B", "-G", "MARKETING_VERSION", "--", "DDDPlayer.xcodeproj/project.pbxproj"],
                         capture_output=True, text=True, check=True).stdout.strip()
json.dump({
    "name": "DDD Player",
    "identifier": "io.github.edembey.dddplayer.source",
    "website": repo,
    "iconURL": icon,
    "apps": [{
        "name": "DDD Player",
        "bundleIdentifier": "io.github.edembey.dddplayer",
        "developerName": "EdemBey",
        "localizedDescription": about,
        "iconURL": icon,
        "category": "entertainment",
        "versions": [{
            "version": version,
            "date": datetime.date.today().isoformat(),
            "localizedDescription": changes,
            "downloadURL": f"{repo}/releases/download/v{version}/{os.path.basename(ipa)}",
            "size": os.path.getsize(ipa),
            "minOSVersion": re.search(r"IPHONEOS_DEPLOYMENT_TARGET = ([\d.]+);", project)[1],
        }],
        "appPermissions": {
            "entitlements": [],
            "privacy": {k: v for k, v in info.items() if k.endswith("UsageDescription")},
        },
    }],
    "news": [],
}, sys.stdout, ensure_ascii=False, indent=2)
