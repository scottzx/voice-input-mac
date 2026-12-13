#!/usr/bin/env python3
"""Generate iOS/VoiceInputiOS.xcodeproj from iOS/ source folders.

Wires three targets:
  1. VoiceInputiOS          (App, links VoiceInputShared + LocalLLMKit from repo root SwiftPM package)
  2. VoiceInputKeyboard     (Custom Keyboard Extension, SharedIPC only — zero LLM/ASR framework overhead)
  3. VoiceInputLiveActivity (WidgetKit Live Activity Extension, SharedIPC only)
"""

from __future__ import annotations

import hashlib
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
IOS_DIR = ROOT / "iOS"
PROJECT_DIR = IOS_DIR / "VoiceInputiOS.xcodeproj"

TEAM_ID = os.environ.get("DEVELOPMENT_TEAM", "3HJ3R6SXAL")
DEPLOYMENT_TARGET = "16.4"
BUNDLE_PREFIX = "work.1agents.VoiceInput"
MARKETING_VERSION = os.environ.get("IOS_MARKETING_VERSION", "1.0.0")
BUILD_NUMBER = os.environ.get("IOS_BUILD_NUMBER", "1")
# 1 = iPhone, 2 = iPad. OTA builds can include iPad ("1,2"); App Store builds stay iPhone-only
# ("1") unless iPad screenshots are provided for the submission.
TARGETED_DEVICE_FAMILY = os.environ.get("IOS_TARGETED_DEVICE_FAMILY", "1")


def make_id(seed: str) -> str:
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def q(val: str) -> str:
    if val and all(c.isalnum() or c in "._/" for c in val):
        return val
    escaped = val.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def collect_swift(subdir: str) -> list[str]:
    base = IOS_DIR / subdir
    if not base.exists():
        return []
    return sorted(str(p.relative_to(IOS_DIR)).replace("\\", "/") for p in base.rglob("*.swift"))


def generate() -> None:
    shared_ipc_all = collect_swift("SharedIPC")
    shared_ipc_keyboard = [
        p for p in shared_ipc_all
        if p.endswith("VoiceInputIPC.swift") or p.endswith("YiJieTheme.swift")
    ]
    shared_keyboard_pure_swift = [
        "../Sources/VoiceInputShared/InlineUtteranceEditor.swift",
        "../Sources/VoiceInputShared/PinyinEngine.swift",
    ]
    app_sources = collect_swift("VoiceInputApp")
    kb_sources = collect_swift("VoiceInputKeyboard")
    la_sources = collect_swift("VoiceInputLiveActivity")

    all_files: dict[str, tuple[str, str]] = {}  # rel_path -> (fileRefId, fileType)

    def add_file(rel_path: str, file_type: str) -> str:
        if rel_path not in all_files:
            all_files[rel_path] = (make_id(f"fileref:{rel_path}"), file_type)
        return all_files[rel_path][0]

    for p in shared_ipc_all + shared_keyboard_pure_swift + app_sources + kb_sources + la_sources:
        add_file(p, "sourcecode.swift")

    for plist in [
        "VoiceInputApp/Info.plist",
        "VoiceInputKeyboard/Info.plist",
        "VoiceInputLiveActivity/Info.plist",
    ]:
        if (IOS_DIR / plist).exists():
            add_file(plist, "text.plist.xml")

    for ent in [
        "VoiceInputApp/VoiceInputApp.entitlements",
        "VoiceInputKeyboard/VoiceInputKeyboard.entitlements",
        "VoiceInputLiveActivity/VoiceInputLiveActivity.entitlements",
    ]:
        if (IOS_DIR / ent).exists():
            add_file(ent, "text.plist.entitlements")

    app_resources: list[tuple[str, str, str]] = []
    kb_resources: list[tuple[str, str, str]] = []
    la_resources: list[tuple[str, str, str]] = []

    app_assets_rel = "VoiceInputApp/Assets.xcassets"
    if (IOS_DIR / app_assets_rel).exists():
        assets_fid = add_file(app_assets_rel, "folder.assetcatalog")
        assets_bfid = make_id(f"bf:App:Resources:{app_assets_rel}")
        app_resources.append((assets_bfid, assets_fid, "Assets.xcassets"))

    for target_name, rel_path, bucket in [
        ("App", "VoiceInputApp/PrivacyInfo.xcprivacy", app_resources),
        ("Keyboard", "VoiceInputKeyboard/PrivacyInfo.xcprivacy", kb_resources),
        ("LiveActivity", "VoiceInputLiveActivity/PrivacyInfo.xcprivacy", la_resources),
    ]:
        if (IOS_DIR / rel_path).exists():
            fid = add_file(rel_path, "text.xml")
            bfid = make_id(f"bf:{target_name}:Resources:{rel_path}")
            bucket.append((bfid, fid, Path(rel_path).name))

    kb_lexicon_rel = "VoiceInputKeyboard/pinyin_lexicon.tsv"
    if (IOS_DIR / kb_lexicon_rel).exists():
        lex_fid = add_file(kb_lexicon_rel, "text.tab-separated-values")
        lex_bfid = make_id(f"bf:Keyboard:Resources:{kb_lexicon_rel}")
        kb_resources.append((lex_bfid, lex_fid, "pinyin_lexicon.tsv"))

    silero_rel = "../Sources/VoiceInputShared/Resources/SileroVAD.mlmodelc"
    if (IOS_DIR / silero_rel).exists():
        silero_fid = add_file(silero_rel, "folder")
        silero_bfid = make_id(f"bf:App:Resources:{silero_rel}")
        app_resources.append((silero_bfid, silero_fid, "SileroVAD.mlmodelc"))

    # Product file references
    app_prod_id = make_id("product:VoiceInputiOS.app")
    kb_prod_id = make_id("product:VoiceInputKeyboard.appex")
    la_prod_id = make_id("product:VoiceInputLiveActivity.appex")

    # Local SwiftPM package & products
    local_pkg_id = make_id("localpkg:..")
    prod_shared_id = make_id("pkgprod:VoiceInputShared")
    prod_llm_id = make_id("pkgprod:LocalLLMKit")
    bf_prod_shared_id = make_id("bf:pkgprod:VoiceInputShared")
    bf_prod_llm_id = make_id("bf:pkgprod:LocalLLMKit")

    # Build files for sources
    def make_source_bfs(target: str, paths: list[str]) -> list[tuple[str, str, str]]:
        out = []
        for p in paths:
            fid = all_files[p][0]
            bfid = make_id(f"bf:{target}:{p}")
            out.append((bfid, fid, Path(p).name))
        return out

    app_bfs = make_source_bfs("App", app_sources + shared_ipc_all)
    kb_bfs = make_source_bfs("Keyboard", kb_sources + shared_ipc_keyboard + shared_keyboard_pure_swift)
    la_bfs = make_source_bfs("LiveActivity", la_sources + shared_ipc_all)

    # Embed extension build files
    bf_embed_kb = make_id("bf:embed:VoiceInputKeyboard.appex")
    bf_embed_la = make_id("bf:embed:VoiceInputLiveActivity.appex")

    # Target IDs
    proj_id = make_id("project:VoiceInputiOS")
    app_target_id = make_id("target:VoiceInputiOS")
    kb_target_id = make_id("target:VoiceInputKeyboard")
    la_target_id = make_id("target:VoiceInputLiveActivity")

    # Build phases
    app_sources_phase = make_id("phase:App:Sources")
    app_frameworks_phase = make_id("phase:App:Frameworks")
    app_resources_phase = make_id("phase:App:Resources")
    app_embed_ext_phase = make_id("phase:App:EmbedAppExtensions")

    kb_sources_phase = make_id("phase:Keyboard:Sources")
    kb_frameworks_phase = make_id("phase:Keyboard:Frameworks")
    kb_resources_phase = make_id("phase:Keyboard:Resources")

    la_sources_phase = make_id("phase:LiveActivity:Sources")
    la_frameworks_phase = make_id("phase:LiveActivity:Frameworks")
    la_resources_phase = make_id("phase:LiveActivity:Resources")

    # Target dependencies
    kb_proxy_id = make_id("proxy:VoiceInputKeyboard")
    la_proxy_id = make_id("proxy:VoiceInputLiveActivity")
    kb_dep_id = make_id("dep:VoiceInputKeyboard")
    la_dep_id = make_id("dep:VoiceInputLiveActivity")

    # Groups
    main_group_id = make_id("group:main")
    products_group_id = make_id("group:Products")
    shared_group_id = make_id("group:SharedIPC")
    app_group_id = make_id("group:VoiceInputApp")
    kb_group_id = make_id("group:VoiceInputKeyboard")
    la_group_id = make_id("group:VoiceInputLiveActivity")

    # Config lists & configs
    proj_cfg_list = make_id("cfglist:project")
    proj_debug = make_id("cfg:project:Debug")
    proj_release = make_id("cfg:project:Release")

    app_cfg_list = make_id("cfglist:App")
    app_debug = make_id("cfg:App:Debug")
    app_release = make_id("cfg:App:Release")

    kb_cfg_list = make_id("cfglist:Keyboard")
    kb_debug = make_id("cfg:Keyboard:Debug")
    kb_release = make_id("cfg:Keyboard:Release")

    la_cfg_list = make_id("cfglist:LiveActivity")
    la_debug = make_id("cfg:LiveActivity:Debug")
    la_release = make_id("cfg:LiveActivity:Release")

    def group_children(prefix: str) -> list[tuple[str, str]]:
        items = []
        for rel, (fid, _) in sorted(all_files.items()):
            if rel.startswith(prefix + "/"):
                items.append((fid, Path(rel).name))
        return items

    lines: list[str] = []
    lines.append("// !$*UTF8*$!")
    lines.append("{")
    lines.append("\tarchiveVersion = 1;")
    lines.append("\tclasses = {")
    lines.append("\t};")
    lines.append("\tobjectVersion = 56;")
    lines.append("\tobjects = {")

    # PBXBuildFile
    lines.append("\n/* Begin PBXBuildFile section */")
    for bfid, fid, name in app_bfs + kb_bfs + la_bfs:
        lines.append(f"\t\t{bfid} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {fid} /* {name} */; }};")
    for bfid, fid, name in app_resources + kb_resources + la_resources:
        lines.append(f"\t\t{bfid} /* {name} in Resources */ = {{isa = PBXBuildFile; fileRef = {fid} /* {name} */; }};")
    lines.append(f"\t\t{bf_prod_shared_id} /* VoiceInputShared in Frameworks */ = {{isa = PBXBuildFile; productRef = {prod_shared_id} /* VoiceInputShared */; }};")
    lines.append(f"\t\t{bf_prod_llm_id} /* LocalLLMKit in Frameworks */ = {{isa = PBXBuildFile; productRef = {prod_llm_id} /* LocalLLMKit */; }};")
    lines.append(f"\t\t{bf_embed_kb} /* VoiceInputKeyboard.appex in Embed Foundation Extensions */ = {{isa = PBXBuildFile; fileRef = {kb_prod_id} /* VoiceInputKeyboard.appex */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};")
    lines.append(f"\t\t{bf_embed_la} /* VoiceInputLiveActivity.appex in Embed Foundation Extensions */ = {{isa = PBXBuildFile; fileRef = {la_prod_id} /* VoiceInputLiveActivity.appex */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};")
    lines.append("/* End PBXBuildFile section */")

    # PBXContainerItemProxy
    lines.append("\n/* Begin PBXContainerItemProxy section */")
    for proxy_id, tgt_id, name in [
        (kb_proxy_id, kb_target_id, "VoiceInputKeyboard"),
        (la_proxy_id, la_target_id, "VoiceInputLiveActivity"),
    ]:
        lines.append(f"\t\t{proxy_id} /* PBXContainerItemProxy */ = {{")
        lines.append("\t\t\tisa = PBXContainerItemProxy;")
        lines.append(f"\t\t\tcontainerPortal = {proj_id} /* Project object */;")
        lines.append("\t\t\tproxyType = 1;")
        lines.append(f"\t\t\tremoteGlobalIDString = {tgt_id};")
        lines.append(f"\t\t\tremoteInfo = {name};")
        lines.append("\t\t};")
    lines.append("/* End PBXContainerItemProxy section */")

    # PBXCopyFilesBuildPhase
    lines.append("\n/* Begin PBXCopyFilesBuildPhase section */")
    lines.append(f"\t\t{app_embed_ext_phase} /* Embed Foundation Extensions */ = {{")
    lines.append("\t\t\tisa = PBXCopyFilesBuildPhase;")
    lines.append("\t\t\tbuildActionMask = 2147483647;")
    lines.append('\t\t\tdstPath = "";')
    lines.append("\t\t\tdstSubfolderSpec = 13;")
    lines.append("\t\t\tfiles = (")
    lines.append(f"\t\t\t\t{bf_embed_kb} /* VoiceInputKeyboard.appex in Embed Foundation Extensions */,")
    lines.append(f"\t\t\t\t{bf_embed_la} /* VoiceInputLiveActivity.appex in Embed Foundation Extensions */,")
    lines.append("\t\t\t);")
    lines.append('\t\t\tname = "Embed Foundation Extensions";')
    lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    lines.append("\t\t};")
    lines.append("/* End PBXCopyFilesBuildPhase section */")

    # PBXFileReference
    lines.append("\n/* Begin PBXFileReference section */")
    for rel, (fid, ftype) in sorted(all_files.items()):
        name = Path(rel).name
        lines.append(f"\t\t{fid} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype}; name = {q(name)}; path = {q(rel)}; sourceTree = \"<group>\"; }};")
    lines.append(f"\t\t{app_prod_id} /* VoiceInputiOS.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = VoiceInputiOS.app; sourceTree = BUILT_PRODUCTS_DIR; }};")
    lines.append(f"\t\t{kb_prod_id} /* VoiceInputKeyboard.appex */ = {{isa = PBXFileReference; explicitFileType = \"wrapper.app-extension\"; includeInIndex = 0; path = VoiceInputKeyboard.appex; sourceTree = BUILT_PRODUCTS_DIR; }};")
    lines.append(f"\t\t{la_prod_id} /* VoiceInputLiveActivity.appex */ = {{isa = PBXFileReference; explicitFileType = \"wrapper.app-extension\"; includeInIndex = 0; path = VoiceInputLiveActivity.appex; sourceTree = BUILT_PRODUCTS_DIR; }};")
    lines.append("/* End PBXFileReference section */")

    # PBXFrameworksBuildPhase
    lines.append("\n/* Begin PBXFrameworksBuildPhase section */")
    lines.append(f"\t\t{app_frameworks_phase} /* Frameworks */ = {{")
    lines.append("\t\t\tisa = PBXFrameworksBuildPhase;")
    lines.append("\t\t\tbuildActionMask = 2147483647;")
    lines.append("\t\t\tfiles = (")
    lines.append(f"\t\t\t\t{bf_prod_shared_id} /* VoiceInputShared in Frameworks */,")
    lines.append(f"\t\t\t\t{bf_prod_llm_id} /* LocalLLMKit in Frameworks */,")
    lines.append("\t\t\t);")
    lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    lines.append("\t\t};")
    for phase_id in [kb_frameworks_phase, la_frameworks_phase]:
        lines.append(f"\t\t{phase_id} /* Frameworks */ = {{")
        lines.append("\t\t\tisa = PBXFrameworksBuildPhase;")
        lines.append("\t\t\tbuildActionMask = 2147483647;")
        lines.append("\t\t\tfiles = (")
        lines.append("\t\t\t);")
        lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        lines.append("\t\t};")
    lines.append("/* End PBXFrameworksBuildPhase section */")

    # PBXGroup
    lines.append("\n/* Begin PBXGroup section */")
    lines.append(f"\t\t{main_group_id} = {{")
    lines.append("\t\t\tisa = PBXGroup;")
    lines.append("\t\t\tchildren = (")
    lines.append(f"\t\t\t\t{shared_group_id} /* SharedIPC */,")
    lines.append(f"\t\t\t\t{app_group_id} /* VoiceInputApp */,")
    lines.append(f"\t\t\t\t{kb_group_id} /* VoiceInputKeyboard */,")
    lines.append(f"\t\t\t\t{la_group_id} /* VoiceInputLiveActivity */,")
    lines.append(f"\t\t\t\t{products_group_id} /* Products */,")
    lines.append("\t\t\t);")
    lines.append('\t\t\tsourceTree = "<group>";')
    lines.append("\t\t};")

    for gid, gname in [
        (shared_group_id, "SharedIPC"),
        (app_group_id, "VoiceInputApp"),
        (kb_group_id, "VoiceInputKeyboard"),
        (la_group_id, "VoiceInputLiveActivity"),
    ]:
        lines.append(f"\t\t{gid} /* {gname} */ = {{")
        lines.append("\t\t\tisa = PBXGroup;")
        lines.append("\t\t\tchildren = (")
        for fid, fname in group_children(gname):
            lines.append(f"\t\t\t\t{fid} /* {fname} */,")
        lines.append("\t\t\t);")
        lines.append(f"\t\t\tname = {gname};")
        lines.append('\t\t\tsourceTree = "<group>";')
        lines.append("\t\t};")

    lines.append(f"\t\t{products_group_id} /* Products */ = {{")
    lines.append("\t\t\tisa = PBXGroup;")
    lines.append("\t\t\tchildren = (")
    lines.append(f"\t\t\t\t{app_prod_id} /* VoiceInputiOS.app */,")
    lines.append(f"\t\t\t\t{kb_prod_id} /* VoiceInputKeyboard.appex */,")
    lines.append(f"\t\t\t\t{la_prod_id} /* VoiceInputLiveActivity.appex */,")
    lines.append("\t\t\t);")
    lines.append("\t\t\tname = Products;")
    lines.append('\t\t\tsourceTree = "<group>";')
    lines.append("\t\t};")
    lines.append("/* End PBXGroup section */")

    # PBXNativeTarget
    lines.append("\n/* Begin PBXNativeTarget section */")
    # Main App
    lines.append(f"\t\t{app_target_id} /* VoiceInputiOS */ = {{")
    lines.append("\t\t\tisa = PBXNativeTarget;")
    lines.append(f"\t\t\tbuildConfigurationList = {app_cfg_list} /* Build configuration list for PBXNativeTarget \"VoiceInputiOS\" */;")
    lines.append("\t\t\tbuildPhases = (")
    lines.append(f"\t\t\t\t{app_sources_phase} /* Sources */,")
    lines.append(f"\t\t\t\t{app_frameworks_phase} /* Frameworks */,")
    lines.append(f"\t\t\t\t{app_resources_phase} /* Resources */,")
    lines.append(f"\t\t\t\t{app_embed_ext_phase} /* Embed Foundation Extensions */,")
    lines.append("\t\t\t);")
    lines.append("\t\t\tbuildRules = (")
    lines.append("\t\t\t);")
    lines.append("\t\t\tdependencies = (")
    lines.append(f"\t\t\t\t{kb_dep_id} /* PBXTargetDependency */,")
    lines.append(f"\t\t\t\t{la_dep_id} /* PBXTargetDependency */,")
    lines.append("\t\t\t);")
    lines.append("\t\t\tname = VoiceInputiOS;")
    lines.append("\t\t\tpackageProductDependencies = (")
    lines.append(f"\t\t\t\t{prod_shared_id} /* VoiceInputShared */,")
    lines.append(f"\t\t\t\t{prod_llm_id} /* LocalLLMKit */,")
    lines.append("\t\t\t);")
    lines.append("\t\t\tproductName = VoiceInputiOS;")
    lines.append(f"\t\t\tproductReference = {app_prod_id} /* VoiceInputiOS.app */;")
    lines.append('\t\t\tproductType = "com.apple.product-type.application";')
    lines.append("\t\t};")

    # Keyboard Extension
    lines.append(f"\t\t{kb_target_id} /* VoiceInputKeyboard */ = {{")
    lines.append("\t\t\tisa = PBXNativeTarget;")
    lines.append(f"\t\t\tbuildConfigurationList = {kb_cfg_list} /* Build configuration list for PBXNativeTarget \"VoiceInputKeyboard\" */;")
    lines.append("\t\t\tbuildPhases = (")
    lines.append(f"\t\t\t\t{kb_sources_phase} /* Sources */,")
    lines.append(f"\t\t\t\t{kb_frameworks_phase} /* Frameworks */,")
    lines.append(f"\t\t\t\t{kb_resources_phase} /* Resources */,")
    lines.append("\t\t\t);")
    lines.append("\t\t\tbuildRules = (")
    lines.append("\t\t\t);")
    lines.append("\t\t\tdependencies = (")
    lines.append("\t\t\t);")
    lines.append("\t\t\tname = VoiceInputKeyboard;")
    lines.append("\t\t\tproductName = VoiceInputKeyboard;")
    lines.append(f"\t\t\tproductReference = {kb_prod_id} /* VoiceInputKeyboard.appex */;")
    lines.append('\t\t\tproductType = "com.apple.product-type.app-extension";')
    lines.append("\t\t};")

    # Live Activity Extension
    lines.append(f"\t\t{la_target_id} /* VoiceInputLiveActivity */ = {{")
    lines.append("\t\t\tisa = PBXNativeTarget;")
    lines.append(f"\t\t\tbuildConfigurationList = {la_cfg_list} /* Build configuration list for PBXNativeTarget \"VoiceInputLiveActivity\" */;")
    lines.append("\t\t\tbuildPhases = (")
    lines.append(f"\t\t\t\t{la_sources_phase} /* Sources */,")
    lines.append(f"\t\t\t\t{la_frameworks_phase} /* Frameworks */,")
    lines.append(f"\t\t\t\t{la_resources_phase} /* Resources */,")
    lines.append("\t\t\t);")
    lines.append("\t\t\tbuildRules = (")
    lines.append("\t\t\t);")
    lines.append("\t\t\tdependencies = (")
    lines.append("\t\t\t);")
    lines.append("\t\t\tname = VoiceInputLiveActivity;")
    lines.append("\t\t\tproductName = VoiceInputLiveActivity;")
    lines.append(f"\t\t\tproductReference = {la_prod_id} /* VoiceInputLiveActivity.appex */;")
    lines.append('\t\t\tproductType = "com.apple.product-type.app-extension";')
    lines.append("\t\t};")
    lines.append("/* End PBXNativeTarget section */")

    # PBXProject
    lines.append("\n/* Begin PBXProject section */")
    lines.append(f"\t\t{proj_id} /* Project object */ = {{")
    lines.append("\t\t\tisa = PBXProject;")
    lines.append("\t\t\tattributes = {")
    lines.append("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
    lines.append("\t\t\t\tLastSwiftUpdateCheck = 1600;")
    lines.append("\t\t\t\tLastUpgradeCheck = 1600;")
    lines.append("\t\t\t};")
    lines.append(f"\t\t\tbuildConfigurationList = {proj_cfg_list} /* Build configuration list for PBXProject \"VoiceInputiOS\" */;")
    lines.append('\t\t\tcompatibilityVersion = "Xcode 14.0";')
    lines.append("\t\t\tdevelopmentRegion = zh-Hans;")
    lines.append("\t\t\thasScannedForEncodings = 0;")
    lines.append("\t\t\tknownRegions = (")
    lines.append("\t\t\t\tzh-Hans,")
    lines.append("\t\t\t\ten,")
    lines.append("\t\t\t\tBase,")
    lines.append("\t\t\t);")
    lines.append(f"\t\t\tmainGroup = {main_group_id};")
    lines.append("\t\t\tpackageReferences = (")
    lines.append(f'\t\t\t\t{local_pkg_id} /* XCLocalSwiftPackageReference ".." */,')
    lines.append("\t\t\t);")
    lines.append(f"\t\t\tproductRefGroup = {products_group_id} /* Products */;")
    lines.append('\t\t\tprojectDirPath = "";')
    lines.append('\t\t\tprojectRoot = "";')
    lines.append("\t\t\ttargets = (")
    lines.append(f"\t\t\t\t{app_target_id} /* VoiceInputiOS */,")
    lines.append(f"\t\t\t\t{kb_target_id} /* VoiceInputKeyboard */,")
    lines.append(f"\t\t\t\t{la_target_id} /* VoiceInputLiveActivity */,")
    lines.append("\t\t\t);")
    lines.append("\t\t};")
    lines.append("/* End PBXProject section */")

    # PBXResourcesBuildPhase
    lines.append("\n/* Begin PBXResourcesBuildPhase section */")
    for phase_id, res_bfs in [
        (app_resources_phase, app_resources),
        (kb_resources_phase, kb_resources),
        (la_resources_phase, la_resources),
    ]:
        lines.append(f"\t\t{phase_id} /* Resources */ = {{")
        lines.append("\t\t\tisa = PBXResourcesBuildPhase;")
        lines.append("\t\t\tbuildActionMask = 2147483647;")
        lines.append("\t\t\tfiles = (")
        for bfid, _, name in res_bfs:
            lines.append(f"\t\t\t\t{bfid} /* {name} in Resources */,")
        lines.append("\t\t\t);")
        lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        lines.append("\t\t};")
    lines.append("/* End PBXResourcesBuildPhase section */")

    # PBXSourcesBuildPhase
    lines.append("\n/* Begin PBXSourcesBuildPhase section */")
    for phase_id, bfs in [
        (app_sources_phase, app_bfs),
        (kb_sources_phase, kb_bfs),
        (la_sources_phase, la_bfs),
    ]:
        lines.append(f"\t\t{phase_id} /* Sources */ = {{")
        lines.append("\t\t\tisa = PBXSourcesBuildPhase;")
        lines.append("\t\t\tbuildActionMask = 2147483647;")
        lines.append("\t\t\tfiles = (")
        for bfid, _, name in bfs:
            lines.append(f"\t\t\t\t{bfid} /* {name} in Sources */,")
        lines.append("\t\t\t);")
        lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
        lines.append("\t\t};")
    lines.append("/* End PBXSourcesBuildPhase section */")

    # PBXTargetDependency
    lines.append("\n/* Begin PBXTargetDependency section */")
    for dep_id, tgt_id, proxy_id, name in [
        (kb_dep_id, kb_target_id, kb_proxy_id, "VoiceInputKeyboard"),
        (la_dep_id, la_target_id, la_proxy_id, "VoiceInputLiveActivity"),
    ]:
        lines.append(f"\t\t{dep_id} /* PBXTargetDependency */ = {{")
        lines.append("\t\t\tisa = PBXTargetDependency;")
        lines.append(f"\t\t\ttarget = {tgt_id} /* {name} */;")
        lines.append(f"\t\t\ttargetProxy = {proxy_id} /* PBXContainerItemProxy */;")
        lines.append("\t\t};")
    lines.append("/* End PBXTargetDependency section */")

    # XCBuildConfiguration
    def emit_cfg(cid: str, name: str, settings: dict[str, object]) -> None:
        lines.append(f"\t\t{cid} /* {name} */ = {{")
        lines.append("\t\t\tisa = XCBuildConfiguration;")
        lines.append("\t\t\tbuildSettings = {")
        for k, v in sorted(settings.items()):
            if isinstance(v, list):
                lines.append(f"\t\t\t\t{k} = (")
                for item in v:
                    lines.append(f"\t\t\t\t\t{q(str(item))},")
                lines.append("\t\t\t\t);")
            else:
                lines.append(f"\t\t\t\t{k} = {q(str(v))};")
        lines.append("\t\t\t};")
        lines.append(f"\t\t\tname = {name};")
        lines.append("\t\t};")

    common_proj = {
        "ALWAYS_SEARCH_USER_PATHS": "NO",
        "CLANG_ENABLE_MODULES": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES",
        "CODE_SIGN_STYLE": "Automatic",
        "CURRENT_PROJECT_VERSION": BUILD_NUMBER,
        "DEVELOPMENT_TEAM": TEAM_ID,
        "ENABLE_STRICT_OBJC_MSGSEND": "YES",
        "IPHONEOS_DEPLOYMENT_TARGET": DEPLOYMENT_TARGET,
        "MARKETING_VERSION": MARKETING_VERSION,
        "SDKROOT": "iphoneos",
        "SUPPORTED_PLATFORMS": "iphoneos",
        "SWIFT_VERSION": "5.0",
        "TARGETED_DEVICE_FAMILY": TARGETED_DEVICE_FAMILY,
    }

    lines.append("\n/* Begin XCBuildConfiguration section */")
    emit_cfg(proj_debug, "Debug", {
        **common_proj,
        "DEBUG_INFORMATION_FORMAT": "dwarf",
        "ENABLE_DEBUG_DYLIB": "NO",
        "ENABLE_PREVIEWS": "NO",
        "GCC_OPTIMIZATION_LEVEL": "0",
        "MTL_ENABLE_DEBUG_INFO": "INCLUDE_SOURCE",
        "ONLY_ACTIVE_ARCH": "YES",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG",
        "SWIFT_OPTIMIZATION_LEVEL": "-Onone",
    })
    emit_cfg(proj_release, "Release", {
        **common_proj,
        "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
        "ENABLE_NS_ASSERTIONS": "NO",
        "SWIFT_COMPILATION_MODE": "wholemodule",
        "SWIFT_OPTIMIZATION_LEVEL": "-O",
        "VALIDATE_PRODUCT": "YES",
    })

    app_common = {
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "CODE_SIGN_ENTITLEMENTS": "VoiceInputApp/VoiceInputApp.entitlements",
        "GENERATE_INFOPLIST_FILE": "NO",
        "INFOPLIST_FILE": "VoiceInputApp/Info.plist",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
        "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE_PREFIX,
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "SWIFT_EMIT_LOC_STRINGS": "YES",
    }
    app_signing = {
        "CODE_SIGN_STYLE": "Manual",
        "CODE_SIGN_IDENTITY": "2AF5653B879560281EC341FA62A7653FD029BB7D",
        "PROVISIONING_PROFILE_SPECIFIER": "VoiceInput iOS Dev",
    }
    emit_cfg(app_debug, "Debug", {**app_common, **app_signing})
    emit_cfg(app_release, "Release", {**app_common, **app_signing})

    kb_common = {
        "APPLICATION_EXTENSION_API_ONLY": "YES",
        "CODE_SIGN_ENTITLEMENTS": "VoiceInputKeyboard/VoiceInputKeyboard.entitlements",
        "GENERATE_INFOPLIST_FILE": "NO",
        "INFOPLIST_FILE": "VoiceInputKeyboard/Info.plist",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks"],
        "PRODUCT_BUNDLE_IDENTIFIER": f"{BUNDLE_PREFIX}.Keyboard",
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "SKIP_INSTALL": "YES",
    }
    kb_signing = {
        "CODE_SIGN_STYLE": "Manual",
        "CODE_SIGN_IDENTITY": "2AF5653B879560281EC341FA62A7653FD029BB7D",
        "PROVISIONING_PROFILE_SPECIFIER": "VoiceInput iOS Keyboard Dev",
    }
    emit_cfg(kb_debug, "Debug", {**kb_common, **kb_signing})
    emit_cfg(kb_release, "Release", {**kb_common, **kb_signing})

    la_common = {
        "APPLICATION_EXTENSION_API_ONLY": "YES",
        "CODE_SIGN_ENTITLEMENTS": "VoiceInputLiveActivity/VoiceInputLiveActivity.entitlements",
        "GENERATE_INFOPLIST_FILE": "NO",
        "INFOPLIST_FILE": "VoiceInputLiveActivity/Info.plist",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks"],
        "PRODUCT_BUNDLE_IDENTIFIER": f"{BUNDLE_PREFIX}.LiveActivity",
        "PRODUCT_NAME": "$(TARGET_NAME)",
        "SKIP_INSTALL": "YES",
    }
    la_signing = {
        "CODE_SIGN_STYLE": "Manual",
        "CODE_SIGN_IDENTITY": "2AF5653B879560281EC341FA62A7653FD029BB7D",
        "PROVISIONING_PROFILE_SPECIFIER": "VoiceInput iOS LiveActivity Dev",
    }
    emit_cfg(la_debug, "Debug", {**la_common, **la_signing})
    emit_cfg(la_release, "Release", {**la_common, **la_signing})
    lines.append("/* End XCBuildConfiguration section */")

    # XCConfigurationList
    lines.append("\n/* Begin XCConfigurationList section */")
    for cl_id, label, dbg, rel in [
        (proj_cfg_list, 'PBXProject "VoiceInputiOS"', proj_debug, proj_release),
        (app_cfg_list, 'PBXNativeTarget "VoiceInputiOS"', app_debug, app_release),
        (kb_cfg_list, 'PBXNativeTarget "VoiceInputKeyboard"', kb_debug, kb_release),
        (la_cfg_list, 'PBXNativeTarget "VoiceInputLiveActivity"', la_debug, la_release),
    ]:
        lines.append(f"\t\t{cl_id} /* Build configuration list for {label} */ = {{")
        lines.append("\t\t\tisa = XCConfigurationList;")
        lines.append("\t\t\tbuildConfigurations = (")
        lines.append(f"\t\t\t\t{dbg} /* Debug */,")
        lines.append(f"\t\t\t\t{rel} /* Release */,")
        lines.append("\t\t\t);")
        lines.append("\t\t\tdefaultConfigurationIsVisible = 0;")
        lines.append("\t\t\tdefaultConfigurationName = Release;")
        lines.append("\t\t};")
    lines.append("/* End XCConfigurationList section */")

    # XCLocalSwiftPackageReference
    lines.append("\n/* Begin XCLocalSwiftPackageReference section */")
    lines.append(f'\t\t{local_pkg_id} /* XCLocalSwiftPackageReference ".." */ = {{')
    lines.append("\t\t\tisa = XCLocalSwiftPackageReference;")
    lines.append("\t\t\trelativePath = ..;")
    lines.append("\t\t};")
    lines.append("/* End XCLocalSwiftPackageReference section */")

    # XCSwiftPackageProductDependency
    lines.append("\n/* Begin XCSwiftPackageProductDependency section */")
    for pid, pname in [
        (prod_shared_id, "VoiceInputShared"),
        (prod_llm_id, "LocalLLMKit"),
    ]:
        lines.append(f"\t\t{pid} /* {pname} */ = {{")
        lines.append("\t\t\tisa = XCSwiftPackageProductDependency;")
        lines.append(f'\t\t\tpackage = {local_pkg_id} /* XCLocalSwiftPackageReference ".." */;')
        lines.append(f"\t\t\tproductName = {pname};")
        lines.append("\t\t};")
    lines.append("/* End XCSwiftPackageProductDependency section */")

    lines.append("\t};")
    lines.append(f"\trootObject = {proj_id} /* Project object */;")
    lines.append("}")

    PROJECT_DIR.mkdir(parents=True, exist_ok=True)
    (PROJECT_DIR / "project.pbxproj").write_text("\n".join(lines) + "\n", encoding="utf-8")

    # Shared scheme
    schemes_dir = PROJECT_DIR / "xcshareddata" / "xcschemes"
    schemes_dir.mkdir(parents=True, exist_ok=True)
    scheme_xml = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{app_target_id}"
               BuildableName = "VoiceInputiOS.app"
               BlueprintName = "VoiceInputiOS"
               ReferencedContainer = "container:VoiceInputiOS.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{app_target_id}"
            BuildableName = "VoiceInputiOS.app"
            BlueprintName = "VoiceInputiOS"
            ReferencedContainer = "container:VoiceInputiOS.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    (schemes_dir / "VoiceInputiOS.xcscheme").write_text(scheme_xml, encoding="utf-8")
    print(f"Generated {PROJECT_DIR}")
    print(f"  App sources:          {len(app_sources)} + {len(shared_ipc_all)} SharedIPC")
    print(f"  Keyboard sources:     {len(kb_sources)} + {len(shared_ipc_keyboard)} SharedIPC")
    print(f"  LiveActivity sources: {len(la_sources)} + {len(shared_ipc_all)} SharedIPC")


if __name__ == "__main__":
    generate()
