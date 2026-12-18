#!/usr/bin/env python3
"""Generate HongGuoAppleTV.xcodeproj/project.pbxproj from the files on disk.

Kept deterministic so the sync workflow can regenerate the project after
upstream assets change. Uses explicit file references (no synchronized groups)
so that .js / .json assets are always treated as resources, never as sources.
"""
from pathlib import Path
import hashlib
import json
import sys

ROOT = Path(__file__).resolve().parent.parent
PROJECT_DIR = ROOT / "HongGuoAppleTV.xcodeproj"
APP_DIR = ROOT / "HongGuoAppleTV"

SWIFT_EXT = {".swift"}
RESOURCE_EXT = {".js", ".json", ".plist", ".png", ".jpg", ".webp"}


def oid(key: str) -> str:
    return hashlib.sha1(("HongGuoAppleTV:" + key).encode()).hexdigest()[:24].upper()


def esc(s: str) -> str:
    return s.replace("\\", "\\\\").replace('"', '\\"')


def main() -> int:
    # Build number is maintained by scripts/sync_upstream.py.
    build = 1
    state_file = ROOT / ".sync-state.json"
    if state_file.exists():
        try:
            build = int(json.loads(state_file.read_text(encoding="utf-8")).get("build", 1))
        except (ValueError, TypeError):
            build = 1
    marketing = "1.0" if build <= 1 else f"1.0.{build}"
    pbx_build = str(build)

    files = sorted(p for p in APP_DIR.rglob("*") if p.is_file() and not p.name.startswith("."))
    sources = [p for p in files if p.suffix in SWIFT_EXT]
    resources = [p for p in files if p.suffix in RESOURCE_EXT and p.name != "Info.plist"]
    if not sources:
        print("no swift sources found", file=sys.stderr)
        return 1

    build_files = []
    file_refs = []
    group_children = []
    source_phase_files = []
    resource_phase_files = []

    def file_type(ext: str) -> str:
        return {
            ".swift": "sourcecode.swift",
            ".js": "sourcecode.javascript",
            ".json": "text.json",
            ".plist": "text.plist.xml",
            ".png": "image.png",
            ".jpg": "image.jpeg",
            ".webp": "image.webp",
        }.get(ext, "file")

    for p in files:
        if p.suffix not in SWIFT_EXT and p not in resources:
            continue
        rel = p.relative_to(ROOT).as_posix()
        fr = oid("fileref:" + rel)
        file_refs.append(
            f'\t\t{fr} /* {p.name} */ = {{isa = PBXFileReference; lastKnownFileType = {file_type(p.suffix)}; path = {esc(p.name)}; sourceTree = "<group>"; }};'
        )
        group_children.append(f'\t\t\t\t{fr} /* {p.name} */,')
        is_source = p.suffix in SWIFT_EXT
        bf = oid("buildfile:" + rel)
        phase = "PBXSourcesBuildPhase" if is_source else "PBXResourcesBuildPhase"
        build_files.append(
            f'\t\t{bf} /* {p.name} in {"Sources" if is_source else "Resources"} */ = {{isa = PBXBuildFile; fileRef = {fr} /* {p.name} */; }};'
        )
        (source_phase_files if is_source else resource_phase_files).append(
            f'\t\t\t\t{bf} /* {p.name} in {"Sources" if is_source else "Resources"} */,'
        )

    # Group hierarchy: main group -> app group -> (Core / App / Resources)
    def group(name: str, children: list, path: str | None = None) -> str:
        gid = oid("group:" + name)
        path_line = f'\t\t\tpath = {esc(path)};' if path else ""
        body = [
            f'\t\t{gid} /* {name} */ = {{',
            '\t\t\tisa = PBXGroup;',
            '\t\t\tchildren = (',
            *children,
            '\t\t\t);',
        ]
        if path_line:
            body.append(path_line)
        body += ['\t\t\tsourceTree = "<group>";', '\t\t};']
        return gid, "\n".join(body)

    # Build nested group structure mirroring directories
    def build_group(dirpath: Path) -> tuple[str, str]:
        gid = oid("group:" + dirpath.relative_to(ROOT).as_posix())
        children_ids = []
        blocks = []
        for child in sorted(dirpath.iterdir()):
            if child.name.startswith("."):
                continue
            if child.is_dir():
                cid, block = build_group(child)
                children_ids.append(f'\t\t\t\t{cid} /* {child.name} */,')
                blocks.append(block)
            elif child.suffix in SWIFT_EXT or child in resources:
                children_ids.append(f'\t\t\t\t{oid("fileref:" + child.relative_to(ROOT).as_posix())} /* {child.name} */,')
        name = dirpath.name if dirpath != ROOT else "Root"
        path = dirpath.name if dirpath != ROOT else None
        own = [
            f'\t\t{gid} /* {name} */ = {{',
            '\t\t\tisa = PBXGroup;',
            '\t\t\tchildren = (',
            *children_ids,
            '\t\t\t);',
        ]
        if path:
            own.append(f'\t\t\tpath = {esc(path)};')
        own += ['\t\t\tsourceTree = "<group>";', '\t\t};']
        return gid, "\n".join(blocks + ["\n".join(own)])

    app_gid, app_blocks = build_group(APP_DIR)
    main_gid = oid("group:main")
    products_gid = oid("group:products")
    product_ref = oid("product:app")

    project_id = oid("project")
    target_id = oid("target")
    sources_phase = oid("phase:sources")
    resources_phase = oid("phase:resources")
    frameworks_phase = oid("phase:frameworks")
    cfg_list_project = oid("cfglist:project")
    cfg_list_target = oid("cfglist:target")
    cfg_proj_debug = oid("cfg:project:debug")
    cfg_proj_release = oid("cfg:project:release")
    cfg_tgt_debug = oid("cfg:target:debug")
    cfg_tgt_release = oid("cfg:target:release")

    pbx = f"""// !$*UTF8*$!
{{
\tarchiveVersion = 1;
\tclasses = {{
\t}};
\tobjectVersion = 60;
\tobjects = {{

/* Begin PBXBuildFile section */
{chr(10).join(build_files)}
/* End PBXBuildFile section */

/* Begin PBXFileReference section */
{chr(10).join(file_refs)}
\t\t{product_ref} /* HongGuoAppleTV.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = HongGuoAppleTV.app; sourceTree = BUILT_PRODUCTS_DIR; }};
/* End PBXFileReference section */

/* Begin PBXFrameworksBuildPhase section */
\t\t{frameworks_phase} /* Frameworks */ = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXFrameworksBuildPhase section */

/* Begin PBXGroup section */
\t\t{main_gid} = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{app_gid} /* HongGuoAppleTV */,
\t\t\t\t{products_gid} /* Products */,
\t\t\t);
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{products_gid} /* Products */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{product_ref} /* HongGuoAppleTV.app */,
\t\t\t);
\t\t\tname = Products;
\t\t\tsourceTree = "<group>";
\t\t}};
{app_blocks}
/* End PBXGroup section */

/* Begin PBXNativeTarget section */
\t\t{target_id} /* HongGuoAppleTV */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {cfg_list_target} /* Build configuration list for PBXNativeTarget "HongGuoAppleTV" */;
\t\t\tbuildPhases = (
\t\t\t\t{sources_phase} /* Sources */,
\t\t\t\t{frameworks_phase} /* Frameworks */,
\t\t\t\t{resources_phase} /* Resources */,
\t\t\t);
\t\t\tbuildRules = (
\t\t\t);
\t\t\tdependencies = (
\t\t\t);
\t\t\tname = HongGuoAppleTV;
\t\t\tproductName = HongGuoAppleTV;
\t\t\tproductReference = {product_ref} /* HongGuoAppleTV.app */;
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};
/* End PBXNativeTarget section */

/* Begin PBXProject section */
\t\t{project_id} /* Project object */ = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 2700;
\t\t\t\tLastUpgradeCheck = 2700;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{target_id} = {{
\t\t\t\t\t\tCreatedOnToolsVersion = 27.0;
\t\t\t\t\t}};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {cfg_list_project} /* Build configuration list for PBXProject "HongGuoAppleTV" */;
\t\t\tcompatibilityVersion = "Xcode 14.0";
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t\t"zh-Hans",
\t\t\t);
\t\t\tmainGroup = {main_gid};
\t\t\tproductRefGroup = {products_gid} /* Products */;
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{target_id} /* HongGuoAppleTV */,
\t\t\t);
\t\t}};
/* End PBXProject section */

/* Begin PBXResourcesBuildPhase section */
\t\t{resources_phase} /* Resources */ = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(resource_phase_files)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */

/* Begin PBXSourcesBuildPhase section */
\t\t{sources_phase} /* Sources */ = {{
\t\t\tisa = PBXSourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = (
{chr(10).join(source_phase_files)}
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */

/* Begin XCBuildConfiguration section */
\t\t{cfg_proj_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCODE_SIGNING_ALLOWED = NO;
\t\t\t\tCOPY_PHASE_STRIP = NO;
\t\t\t\tDEBUG_INFORMATION_FORMAT = dwarf;
\t\t\t\tENABLE_TESTABILITY = YES;
\t\t\t\tGCC_OPTIMIZATION_LEVEL = 0;
\t\t\t\tGCC_PREPROCESSOR_DEFINITIONS = (
\t\t\t\t\t"DEBUG=1",
\t\t\t\t\t"$(inherited)",
\t\t\t\t);
\t\t\t\tIPHONEOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tMTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;
\t\t\t\tONLY_ACTIVE_ARCH = YES;
\t\t\t\tSDKROOT = appletvos;
\t\t\t\tSWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-Onone";
\t\t\t\tTVOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{cfg_proj_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_MODULES = YES;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCODE_SIGNING_ALLOWED = NO;
\t\t\t\tCOPY_PHASE_STRIP = YES;
\t\t\t\tDEBUG_INFORMATION_FORMAT = "dwarf-with-dsym";
\t\t\t\tENABLE_NS_ASSERTIONS = NO;
\t\t\t\tMTL_ENABLE_DEBUG_INFO = NO;
\t\t\t\tSDKROOT = appletvos;
\t\t\t\tSWIFT_COMPILATION_MODE = wholemodule;
\t\t\t\tSWIFT_OPTIMIZATION_LEVEL = "-O";
\t\t\t\tTVOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t\tVALIDATE_PRODUCT = YES;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
\t\t{cfg_tgt_debug} /* Debug */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = "";
\t\t\t\tCODE_SIGNING_ALLOWED = NO;
\t\t\t\tCODE_SIGNING_REQUIRED = NO;
\t\t\t\tCURRENT_PROJECT_VERSION = {pbx_build};
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = HongGuoAppleTV/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = {marketing};
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.championchann.HongGuoAppleTV;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSUPPORTED_PLATFORMS = "appletvos appletvsimulator";
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = 3;
\t\t\t\tTVOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t}};
\t\t\tname = Debug;
\t\t}};
\t\t{cfg_tgt_release} /* Release */ = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = "";
\t\t\t\tCODE_SIGNING_ALLOWED = NO;
\t\t\t\tCODE_SIGNING_REQUIRED = NO;
\t\t\t\tCURRENT_PROJECT_VERSION = {pbx_build};
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tINFOPLIST_FILE = HongGuoAppleTV/Info.plist;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = (
\t\t\t\t\t"$(inherited)",
\t\t\t\t\t"@executable_path/Frameworks",
\t\t\t\t);
\t\t\t\tMARKETING_VERSION = {marketing};
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.championchann.HongGuoAppleTV;
\t\t\t\tPRODUCT_NAME = "$(TARGET_NAME)";
\t\t\t\tSUPPORTED_PLATFORMS = "appletvos appletvsimulator";
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;
\t\t\t\tSWIFT_VERSION = 5.0;
\t\t\t\tTARGETED_DEVICE_FAMILY = 3;
\t\t\t\tTVOS_DEPLOYMENT_TARGET = 17.0;
\t\t\t}};
\t\t\tname = Release;
\t\t}};
/* End XCBuildConfiguration section */

/* Begin XCConfigurationList section */
\t\t{cfg_list_project} /* Build configuration list for PBXProject "HongGuoAppleTV" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{cfg_proj_debug} /* Debug */,
\t\t\t\t{cfg_proj_release} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
\t\t{cfg_list_target} /* Build configuration list for PBXNativeTarget "HongGuoAppleTV" */ = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{cfg_tgt_debug} /* Debug */,
\t\t\t\t{cfg_tgt_release} /* Release */,
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};
/* End XCConfigurationList section */
\t}};
\trootObject = {project_id} /* Project object */;
}}
"""
    if not PROJECT_DIR.exists():
        PROJECT_DIR.mkdir(parents=True)
    (PROJECT_DIR / "project.pbxproj").write_text(pbx)
    print(f"generated project.pbxproj with {len(sources)} sources and {len(resources)} resources")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
