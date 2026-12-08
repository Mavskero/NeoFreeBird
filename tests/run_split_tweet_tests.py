#!/usr/bin/env python3
"""Run production split-column geometry against a self-sizing UIKit feed."""
import argparse
import json
import platform
import plistlib
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--simulator', required=True, help='UDID of a booted iOS simulator')
parser.add_argument('--build-dir', required=True, type=Path)
parser.add_argument('--baseline', action='store_true', help='Compare against the v7.4.0-mav.15 split implementation')
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
build = args.build_dir.resolve()
build.mkdir(parents=True, exist_ok=True)
source = (root/'src/Hooks/SplitTweetView/SplitTweetView.x').read_text()
transition = root/'src/Hooks/SplitTweetView/SplitTweetTransition.m'
if args.baseline:
    # The cover is implemented in a separate translation unit. Both parts must
    # come from the tag or the comparison mixes different transition algorithms.
    baseline_dir = build/'baseline'
    baseline_dir.mkdir(exist_ok=True)
    transition = baseline_dir/'SplitTweetTransition.m'
    for name in ['SplitTweetTransition.m', 'SplitTweetTransition.h', 'SplitTweetView.h']:
        contents = subprocess.check_output(['git', 'show', 'v7.4.0-mav.15:src/Hooks/SplitTweetView/'+name], cwd=root)
        (baseline_dir/name).write_bytes(contents)
    source = subprocess.check_output(['git', 'show', 'v7.4.0-mav.15:src/Hooks/SplitTweetView/SplitTweetView.x'], cwd=root, text=True)
# Compile the same container and routing state as the tweak, without Logos hooks.
implementation = source.partition('%group BHTIPadModernTweetColumn')[0]
assert '@implementation BHTSplitTweetHostController' in implementation and '@implementation BHTSplitTweetState' in implementation
host_source = (baseline_dir if args.baseline else build)/'SplitTweetHost.m'
host_source.write_text(implementation)
bundle = build/'SplitTransitionTests.app'
bundle.mkdir(exist_ok=True)
identifier = 'com.neofreebird.split-transition-tests'
with (bundle/'Info.plist').open('wb') as f:
    plistlib.dump({'CFBundleIdentifier': identifier, 'CFBundleExecutable': 'SplitTransitionTests', 'CFBundleName': 'Split Transition Tests', 'CFBundleVersion': '1', 'CFBundleShortVersionString': '1.0', 'CFBundlePackageType': 'APPL', 'LSRequiresIPhoneOS': True, 'MinimumOSVersion': '15.0', 'UIDeviceFamily': [1, 2], 'UILaunchScreen': {}, 'UIRequiresFullScreen': True, 'UIApplicationSceneManifest': {'UIApplicationSupportsMultipleScenes': False, 'UISceneConfigurations': {'UIWindowSceneSessionRoleApplication': [{'UISceneConfigurationName': 'Tests', 'UISceneDelegateClassName': 'SplitTestApp'}]}}, 'UISupportedInterfaceOrientations': ['UIInterfaceOrientationPortrait', 'UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight']}, f)
sdk = subprocess.check_output(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path'], text=True).strip()
sources = [
    host_source, transition, root/'src/Hooks/SplitTweetView/SplitTweetView.m',
    root/'src/Hooks/BackGesture/BackGesture.m', root/'src/Hooks/BackGesture/BackGestureWidth.m',
    root/'src/Core/BHTBundle.m', root/'tests/SplitBackGestureTests.m', root/'tests/SplitTweetTransitionTests.m',
]
subprocess.run([
    'xcrun', '--sdk', 'iphonesimulator', 'clang', '-target', platform.machine()+'-apple-ios15.0-simulator',
    '-isysroot', sdk, '-fobjc-arc', '-Wno-incomplete-implementation', '-Wno-deprecated-declarations',
    '-Wno-nullability-completeness', '-I'+str(root/'src'), '-I'+str(root/'src/Hooks/SplitTweetView'),
    '-I'+str(root/'deps/ffmpeg-kit-next/upstream/apple/src'), *map(str, sources), '-framework', 'Foundation',
    '-framework', 'UIKit', '-framework', 'QuartzCore', '-framework', 'CoreGraphics', '-framework', 'CoreText',
    '-o', str(bundle/'SplitTransitionTests'),
], check=True)
subprocess.run(['codesign', '--force', '--sign', '-', str(bundle)], check=True)
subprocess.run(['xcrun', 'simctl', 'install', args.simulator, str(bundle)], check=True)
container = Path(subprocess.check_output(['xcrun', 'simctl', 'get_app_container', args.simulator, identifier, 'data'], text=True).strip())
for name in ['results.json', 'before.png', 'mid_open.png', 'stopped.png', 'open.png', 'mid_close.png', 'closed.png']:
    (container/'Documents'/name).unlink(missing_ok=True)
subprocess.run(['xcrun', 'simctl', 'launch', '--terminate-running-process', '--console', args.simulator, identifier, '-sample-midpoint'], timeout=100)
report = json.loads((container/'Documents/results.json').read_text())
for name in ['results.json', 'before.png', 'mid_open.png', 'stopped.png', 'open.png', 'mid_close.png', 'closed.png']:
    src = container/'Documents'/name
    if src.exists():
        (build/name).write_bytes(src.read_bytes())
print(json.dumps(report, indent=2))
if not args.baseline and not report['passed']:
    raise SystemExit(1)
