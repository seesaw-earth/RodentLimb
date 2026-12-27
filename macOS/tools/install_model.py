#!/usr/bin/env python3
"""Install the pose models into the RodentLimb for Mac Xcode project.

Usage (from the RodentLimb-Mac folder):
  python3 tools/install_model.py --fp16 ~/Downloads/CylinderPose7_FP16_640.mlpackage.zip   (visible light, default)
  python3 tools/install_model.py --nir ~/Downloads/PalmReaderPose8_640_W8A16.mlpackage.zip (near-infrared dark box)
  python3 tools/install_model.py --side RodentLimb-OpenField/RodentLimbMac/Models/side.mlpackage  (open field, side view)
Accepts either the .mlpackage.zip exported from Colab or an unpacked .mlpackage folder.
You can also point it at the copy already installed in CylinderPose:
  python3 tools/install_model.py --v2 ~/Downloads/CylinderPose_DualModel_AB/CylinderPose/CylinderPose/Models/CylinderMousePoseV2.mlpackage

The Xcode project uses a synchronized folder, so the package is picked up automatically —
do not drag it into Xcode again.
"""
import argparse, pathlib, shutil, sys, tempfile, zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEST = ROOT / 'RodentLimbMac' / 'Models'
NAME = 'CylinderMousePoseV2.mlpackage'
NIR_NAME = 'PalmReaderPose8_640_W8A16.mlpackage'
FP16_NAME = 'CylinderPose7_FP16_640.mlpackage'
SIDE_NAME = 'SideViewPose8_960.mlpackage'


def locate(path, work):
    src = pathlib.Path(path).expanduser().resolve()
    if not src.exists():
        raise ValueError(f'Not found / 找不到: {src}')
    if src.is_dir() and src.suffix == '.mlpackage':
        pkg = src
    elif src.is_file() and src.suffix.lower() == '.zip':
        with zipfile.ZipFile(src) as z:
            for item in z.infolist():
                out = (work / item.filename).resolve()
                if not str(out).startswith(str(work.resolve())):
                    raise ValueError('Unsafe path in ZIP / ZIP 包含不安全路径')
            z.extractall(work)
        found = [p for p in work.rglob('*.mlpackage') if '__MACOSX' not in p.parts]
        if len(found) != 1:
            raise ValueError(f'Expected exactly one .mlpackage in the ZIP, found {len(found)}')
        pkg = found[0]
    else:
        raise ValueError(f'Use a .mlpackage folder or a .zip containing one: {src}')
    if not (pkg / 'Manifest.json').exists():
        raise ValueError(f'{pkg} has no Manifest.json — incomplete Core ML package')
    return pkg


def install(src, name, tmp):
    pkg = locate(src, pathlib.Path(tmp))
    target = DEST / name
    staging = DEST / (name + '.installing')
    if staging.exists():
        shutil.rmtree(staging)
    shutil.copytree(pkg, staging)
    if target.exists():
        shutil.rmtree(target)
    staging.rename(target)
    size = sum(f.stat().st_size for f in target.rglob('*') if f.is_file()) / 1e6
    print(f'OK: {target} ({size:.1f} MB)')


def main():
    ap = argparse.ArgumentParser(description='Install the RodentLimb pose models')
    ap.add_argument('--nir', help='PalmReaderPose8_640_W8A16 .mlpackage or .zip (near-infrared dark box)')
    ap.add_argument('--fp16', help='CylinderPose7_FP16_640 .mlpackage or .zip (visible light, half precision)')
    ap.add_argument('--side', help='SideViewPose8_960 .mlpackage or .zip (open field, side view; the side app\'s side.mlpackage)')
    args = ap.parse_args()
    if not (args.nir or args.fp16 or args.side):
        ap.error('give --fp16, --nir and/or --side')
    DEST.mkdir(parents=True, exist_ok=True)
    for src, name in ((args.fp16, FP16_NAME), (args.nir, NIR_NAME), (args.side, SIDE_NAME)):
        if src:
            with tempfile.TemporaryDirectory() as tmp:
                install(src, name, tmp)
    print('Open macOS/RodentLimb.xcodeproj, Product > Clean Build Folder, then Run.')
    print('打开 macOS/RodentLimb.xcodeproj，Product > Clean Build Folder，然后运行。')


if __name__ == '__main__':
    try:
        main()
    except Exception as exc:
        print('ERROR:', exc, file=sys.stderr)
        sys.exit(1)
