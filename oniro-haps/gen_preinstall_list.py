#!/usr/bin/env python3
# Copyright (c) 2026 Eclipse Oniro for OpenHarmony contributors.
# SPDX-License-Identifier: Apache-2.0
"""Splice the Oniro distribution HAPs into the product's preinstall list.

The committed install_list.json describes the default (stock) image, which
carries no Oniro-built HAP. When the build opts in with
`oniro_install_custom_haps=true`, BMS also needs a preinstall entry per
installed bundle, or the HAPs land in /system/app but are never installed.

Entries are derived from oniro-haps.json so the descriptor stays the single
source of truth: an app added there needs no change here.

Optional features that ship a front-end HAP of their own (Android app support:
hybris_generic_soc_feature_waydroid) pass its directory with --app-dir; that
works with or without the Oniro HAP set.
"""
import argparse
import json


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--install-list', required=True,
                    help='committed stock install_list.json')
    ap.add_argument('--descriptor',
                    help='oniro-haps.json (omit when the Oniro HAP set is off)')
    ap.add_argument('--app-dir', action='append', default=[],
                    help='extra removable app dir, e.g. /system/app/<bundle>')
    ap.add_argument('--watch', action='store_true',
                    help='leave out the apps marked "watch": false')
    ap.add_argument('--output', required=True)
    args = ap.parse_args()

    with open(args.install_list, encoding='utf-8') as f:
        install_list = json.load(f)
    descriptor = {'apps': []}
    if args.descriptor:
        with open(args.descriptor, encoding='utf-8') as f:
            descriptor = json.load(f)

    entries = install_list.setdefault('install_list', [])
    present = {e.get('app_dir') for e in entries}

    for app in descriptor['apps']:
        if args.watch and not app.get('watch', True):
            continue
        for module in app['modules']:
            app_dir = '/system/' + module['install_dir']
            # Already listed, so leave it alone. This is what keeps an app that
            # REPLACES a stock hap out of the additions below: the camera takes
            # over com.ohos.camera, which the committed list already carries as
            # removable:false, and re-adding it would declare a platform app
            # removable.
            if app_dir in present:
                continue
            # Removable by default: these are add-on applications, not platform
            # services, so the user must be able to uninstall them. An app the
            # system depends on opts out with "removable": false.
            entries.append({'app_dir': app_dir,
                            'removable': app.get('removable', True)})
            present.add(app_dir)

    for app_dir in args.app_dir:
        if app_dir not in present:
            entries.append({'app_dir': app_dir, 'removable': True})
            present.add(app_dir)

    with open(args.output, 'w', encoding='utf-8') as f:
        json.dump(install_list, f, indent=4, ensure_ascii=False)
        f.write('\n')


if __name__ == '__main__':
    main()
