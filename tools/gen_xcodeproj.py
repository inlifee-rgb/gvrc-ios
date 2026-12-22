#!/usr/bin/env python3
"""Generate GvrcIOS.xcodeproj (project.pbxproj + shared scheme) from the source tree.

Usage:  python tools/gen_xcodeproj.py
Zero third-party dependencies; deterministic IDs derived from file paths so re-running
does not produce noisy diffs.
"""
import hashlib
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = "GvrcIOS"
SRC = os.path.join(ROOT, APP)
PROJ = os.path.join(ROOT, APP + ".xcodeproj")
SCHEME_DIR = os.path.join(PROJ, "xcshareddata", "xcschemes")

BUNDLE_ID = "com.gvrc.remote.ios"
DEPLOYMENT_TARGET = "15.0"
MARKETING_VERSION = "0.7.0"
BUILD_NUMBER = "11"


def oid(*parts):
    return hashlib.md5("|".join(parts).encode("utf-8")).hexdigest()[:24].upper()


def q(s):
    if s == "":
        return '""'
    ok = all(c.isalnum() or c in "_./$" for c in s)
    if ok:
        return s
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def collect_swift():
    files = []
    for base, _dirs, names in os.walk(SRC):
        for n in sorted(names):
            if n.endswith(".swift"):
                rel = os.path.relpath(os.path.join(base, n), SRC).replace("\\", "/")
                files.append(rel)
    files.sort()
    return files


def group_tree(files):
    """Build nested dict: {'files': [...], 'dirs': {...}}."""
    tree = {"files": [], "dirs": {}}
    for rel in files:
        parts = rel.split("/")
        node = tree
        for p in parts[:-1]:
            node = node["dirs"].setdefault(p, {"files": [], "dirs": {}})
        node["files"].append(parts[-1])
    return tree


def emit_group(name, path, node, lines, refs, children_ids):
    gid = oid("group", APP if path == "" else path)
    block = []
    block.append(f"\t\t{gid} /* {name} */ = {{")
    block.append("\t\t\tisa = PBXGroup;")
    block.append("\t\t\tchildren = (")
    for f in node["files"]:
        if f.endswith(".swift"):
            block.append(f"\t\t\t\t{oid('fileref', path + '/' + f if path else f)} /* {f} */,")
        elif f == "Assets.xcassets":
            block.append(f"\t\t\t\t{oid('fileref', 'Assets.xcassets')} /* Assets.xcassets */,")
        elif f == "Info.plist":
            block.append(f"\t\t\t\t{oid('fileref', 'Info.plist')} /* Info.plist */,")
    sub_groups = []
    for dname, dnode in sorted(node["dirs"].items()):
        sub_path = (path + "/" + dname) if path else dname
        block.append(f"\t\t\t\t{oid('group', sub_path)} /* {dname} */,")
        sub_groups.append((dname, sub_path, dnode))
    block.append("\t\t\t);")
    if path:
        block.append(f"\t\t\tpath = {q(path)};")
    else:
        # 根组指向 GvrcIOS 源码目录，子组 path 相对它解析
        block.append(f"\t\t\tpath = {q(APP)};")
    block.append("\t\t\tsourceTree = \"<group>\";")
    block.append("\t\t};")
    lines.extend(block)
    for dname, sub_path, dnode in sub_groups:
        emit_group(dname, sub_path, dnode, lines, refs, children_ids)
    children_ids.append((gid, name))
    return gid


def main():
    swift_files = collect_swift()
    assert swift_files, "no swift files found"

    # Build tree including Assets.xcassets / Info.plist at app root
    tree = group_tree(swift_files)
    tree["files"].extend(["Assets.xcassets", "Info.plist"])

    product_id = oid("product", APP + ".app")
    project_id = oid("project", APP)
    target_id = oid("target", APP)
    main_group = oid("group", "root")
    app_group = oid("group", APP)
    products_group = oid("group", "Products")
    sources_phase = oid("phase", "sources")
    frameworks_phase = oid("phase", "frameworks")
    resources_phase = oid("phase", "resources")
    proj_cfg_list = oid("cfglist", "project")
    target_cfg_list = oid("cfglist", "target")
    proj_debug = oid("cfg", "project", "Debug")
    proj_release = oid("cfg", "project", "Release")
    target_debug = oid("cfg", "target", "Debug")
    target_release = oid("cfg", "target", "Release")

    build_files = []
    for rel in swift_files:
        name = rel.split("/")[-1]
        build_files.append((oid("buildfile", rel), oid("fileref", rel), name))
    assets_bf = oid("buildfile", "Assets.xcassets")
    assets_ref = oid("fileref", "Assets.xcassets")
    plist_ref = oid("fileref", "Info.plist")

    out = []
    out.append("// !$*UTF8*$!")
    out.append("{")
    out.append("\tarchiveVersion = 1;")
    out.append("\tclasses = {")
    out.append("\t};")
    out.append("\tobjectVersion = 56;")
    out.append("\tobjects = {")

    # PBXBuildFile
    out.append("")
    out.append("/* Begin PBXBuildFile section */")
    for bf, ref, name in build_files:
        out.append(f"\t\t{bf} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};")
    out.append(f"\t\t{assets_bf} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {assets_ref} /* Assets.xcassets */; }};")
    out.append("/* End PBXBuildFile section */")

    # PBXFileReference
    out.append("")
    out.append("/* Begin PBXFileReference section */")
    out.append(f"\t\t{product_id} /* {APP}.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = {APP}.app; sourceTree = BUILT_PRODUCTS_DIR; }};")
    for rel in swift_files:
        name = rel.split("/")[-1]
        out.append(f"\t\t{oid('fileref', rel)} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {q(name)}; sourceTree = \"<group>\"; }};")
    out.append(f"\t\t{assets_ref} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = \"<group>\"; }};")
    out.append(f"\t\t{plist_ref} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = \"<group>\"; }};")
    out.append("/* End PBXFileReference section */")

    # PBXFrameworksBuildPhase
    out.append("")
    out.append("/* Begin PBXFrameworksBuildPhase section */")
    out.append(f"\t\t{frameworks_phase} /* Frameworks */ = {{")
    out.append("\t\t\tisa = PBXFrameworksBuildPhase;")
    out.append("\t\t\tbuildActionMask = 2147483647;")
    out.append("\t\t\tfiles = (")
    out.append("\t\t\t);")
    out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    out.append("\t\t};")
    out.append("/* End PBXFrameworksBuildPhase section */")

    # PBXGroup
    out.append("")
    out.append("/* Begin PBXGroup section */")
    out.append(f"\t\t{main_group} = {{")
    out.append("\t\t\tisa = PBXGroup;")
    out.append("\t\t\tchildren = (")
    out.append(f"\t\t\t\t{app_group} /* {APP} */,")
    out.append(f"\t\t\t\t{products_group} /* Products */,")
    out.append("\t\t\t);")
    out.append("\t\t\tsourceTree = \"<group>\";")
    out.append("\t\t};")
    out.append(f"\t\t{products_group} /* Products */ = {{")
    out.append("\t\t\tisa = PBXGroup;")
    out.append("\t\t\tchildren = (")
    out.append(f"\t\t\t\t{product_id} /* {APP}.app */,")
    out.append("\t\t\t);")
    out.append("\t\t\tname = Products;")
    out.append("\t\t\tsourceTree = \"<group>\";")
    out.append("\t\t};")
    group_lines = []
    emit_group(APP, "", tree, group_lines, None, [])
    out.extend(group_lines)
    out.append("/* End PBXGroup section */")

    # PBXNativeTarget
    out.append("")
    out.append("/* Begin PBXNativeTarget section */")
    out.append(f"\t\t{target_id} /* {APP} */ = {{")
    out.append("\t\t\tisa = PBXNativeTarget;")
    out.append(f"\t\t\tbuildConfigurationList = {target_cfg_list} /* Build configuration list for PBXNativeTarget \"{APP}\" */;")
    out.append("\t\t\tbuildPhases = (")
    out.append(f"\t\t\t\t{sources_phase} /* Sources */,")
    out.append(f"\t\t\t\t{frameworks_phase} /* Frameworks */,")
    out.append(f"\t\t\t\t{resources_phase} /* Resources */,")
    out.append("\t\t\t);")
    out.append("\t\t\tbuildRules = (")
    out.append("\t\t\t);")
    out.append("\t\t\tdependencies = (")
    out.append("\t\t\t);")
    out.append(f"\t\t\tname = {APP};")
    out.append(f"\t\t\tproductName = {APP};")
    out.append(f"\t\t\tproductReference = {product_id} /* {APP}.app */;")
    out.append("\t\t\tproductType = \"com.apple.product-type.application\";")
    out.append("\t\t};")
    out.append("/* End PBXNativeTarget section */")

    # PBXProject
    out.append("")
    out.append("/* Begin PBXProject section */")
    out.append(f"\t\t{project_id} /* Project object */ = {{")
    out.append("\t\t\tisa = PBXProject;")
    out.append("\t\t\tattributes = {")
    out.append("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
    out.append("\t\t\t\tLastSwiftUpdateCheck = 1500;")
    out.append("\t\t\t\tLastUpgradeCheck = 1500;")
    out.append("\t\t\t\tTargetAttributes = {")
    out.append(f"\t\t\t\t\t{target_id} = {{")
    out.append("\t\t\t\t\t\tCreatedOnToolsVersion = 15.0;")
    out.append("\t\t\t\t\t};")
    out.append("\t\t\t\t};")
    out.append("\t\t\t};")
    out.append(f"\t\t\tbuildConfigurationList = {proj_cfg_list} /* Build configuration list for PBXProject \"{APP}\" */;")
    out.append("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
    out.append("\t\t\tdevelopmentRegion = en;")
    out.append("\t\t\thasScannedForEncodings = 0;")
    out.append("\t\t\tknownRegions = (")
    out.append("\t\t\t\ten,")
    out.append("\t\t\t\tBase,")
    out.append("\t\t\t\t\"zh-Hans\",")
    out.append("\t\t\t);")
    out.append(f"\t\t\tmainGroup = {main_group};")
    out.append(f"\t\t\tproductRefGroup = {products_group} /* Products */;")
    out.append("\t\t\tprojectDirPath = \"\";")
    out.append("\t\t\tprojectRoot = \"\";")
    out.append("\t\t\ttargets = (")
    out.append(f"\t\t\t\t{target_id} /* {APP} */,")
    out.append("\t\t\t);")
    out.append("\t\t};")
    out.append("/* End PBXProject section */")

    # PBXResourcesBuildPhase
    out.append("")
    out.append("/* Begin PBXResourcesBuildPhase section */")
    out.append(f"\t\t{resources_phase} /* Resources */ = {{")
    out.append("\t\t\tisa = PBXResourcesBuildPhase;")
    out.append("\t\t\tbuildActionMask = 2147483647;")
    out.append("\t\t\tfiles = (")
    out.append(f"\t\t\t\t{assets_bf} /* Assets.xcassets in Resources */,")
    out.append("\t\t\t);")
    out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    out.append("\t\t};")
    out.append("/* End PBXResourcesBuildPhase section */")

    # PBXSourcesBuildPhase
    out.append("")
    out.append("/* Begin PBXSourcesBuildPhase section */")
    out.append(f"\t\t{sources_phase} /* Sources */ = {{")
    out.append("\t\t\tisa = PBXSourcesBuildPhase;")
    out.append("\t\t\tbuildActionMask = 2147483647;")
    out.append("\t\t\tfiles = (")
    for bf, _ref, name in build_files:
        out.append(f"\t\t\t\t{bf} /* {name} in Sources */,")
    out.append("\t\t\t);")
    out.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    out.append("\t\t};")
    out.append("/* End PBXSourcesBuildPhase section */")

    # XCBuildConfiguration
    common_project = [
        "ALWAYS_SEARCH_USER_PATHS = NO;",
        "CLANG_ANALYZER_NONNULL = YES;",
        "CLANG_ENABLE_MODULES = YES;",
        "CLANG_ENABLE_OBJC_ARC = YES;",
        "CLANG_ENABLE_OBJC_WEAK = YES;",
        "ENABLE_STRICT_OBJC_MSGSEND = YES;",
        "GCC_C_LANGUAGE_STANDARD = gnu11;",
        "IPHONEOS_DEPLOYMENT_TARGET = %s;" % DEPLOYMENT_TARGET,
        "SDKROOT = iphoneos;",
        "SWIFT_VERSION = 5.0;",
        "TARGETED_DEVICE_FAMILY = \"1,2\";",
    ]
    proj_debug_settings = common_project + [
        "DEBUG_INFORMATION_FORMAT = dwarf;",
        "ENABLE_TESTABILITY = YES;",
        "GCC_DYNAMIC_NO_PIC = NO;",
        "GCC_OPTIMIZATION_LEVEL = 0;",
        "GCC_PREPROCESSOR_DEFINITIONS = (",
        "\t\t\t\t\t\"DEBUG=1\",",
        "\t\t\t\t\t\"$(inherited)\",",
        "\t\t\t\t);",
        "MTL_ENABLE_DEBUG_INFO = INCLUDE_SOURCE;",
        "ONLY_ACTIVE_ARCH = YES;",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;",
        "SWIFT_OPTIMIZATION_LEVEL = \"-Onone\";",
    ]
    proj_release_settings = common_project + [
        "DEBUG_INFORMATION_FORMAT = \"dwarf-with-dsym\";",
        "ENABLE_NS_ASSERTIONS = NO;",
        "MTL_ENABLE_DEBUG_INFO = NO;",
        "SWIFT_COMPILATION_MODE = wholemodule;",
        "SWIFT_OPTIMIZATION_LEVEL = \"-O\";",
        "VALIDATE_PRODUCT = YES;",
    ]
    target_common = [
        "ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;",
        "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME = AccentColor;",
        "CODE_SIGN_STYLE = Automatic;",
        "CURRENT_PROJECT_VERSION = %s;" % BUILD_NUMBER,
        "DEVELOPMENT_TEAM = \"\";",
        "ENABLE_PREVIEWS = YES;",
        "GENERATE_INFOPLIST_FILE = NO;",
        "INFOPLIST_FILE = %s/Info.plist;" % APP,
        "IPHONEOS_DEPLOYMENT_TARGET = %s;" % DEPLOYMENT_TARGET,
        "LD_RUNPATH_SEARCH_PATHS = (",
        "\t\t\t\t\t\"$(inherited)\",",
        "\t\t\t\t\t\"@executable_path/Frameworks\",",
        "\t\t\t\t);",
        "MARKETING_VERSION = %s;" % MARKETING_VERSION,
        "PRODUCT_BUNDLE_IDENTIFIER = %s;" % BUNDLE_ID,
        "PRODUCT_NAME = \"$(TARGET_NAME)\";",
        "SWIFT_EMIT_LOC_STRINGS = YES;",
        "SWIFT_VERSION = 5.0;",
        "TARGETED_DEVICE_FAMILY = \"1,2\";",
    ]

    def emit_cfg(cid, name, settings):
        out.append(f"\t\t{cid} /* {name} */ = {{")
        out.append("\t\t\tisa = XCBuildConfiguration;")
        out.append("\t\t\tbuildSettings = {")
        for s in settings:
            out.append("\t\t\t\t" + s)
        out.append("\t\t\t};")
        out.append(f"\t\t\tname = {name};")
        out.append("\t\t};")

    out.append("")
    out.append("/* Begin XCBuildConfiguration section */")
    emit_cfg(proj_debug, "Debug", proj_debug_settings)
    emit_cfg(proj_release, "Release", proj_release_settings)
    emit_cfg(target_debug, "Debug", target_common)
    emit_cfg(target_release, "Release", target_common)
    out.append("/* End XCBuildConfiguration section */")

    # XCConfigurationList
    out.append("")
    out.append("/* Begin XCConfigurationList section */")
    out.append(f"\t\t{proj_cfg_list} /* Build configuration list for PBXProject \"{APP}\" */ = {{")
    out.append("\t\t\tisa = XCConfigurationList;")
    out.append("\t\t\tbuildConfigurations = (")
    out.append(f"\t\t\t\t{proj_debug} /* Debug */,")
    out.append(f"\t\t\t\t{proj_release} /* Release */,")
    out.append("\t\t\t);")
    out.append("\t\t\tdefaultConfigurationIsVisible = 0;")
    out.append("\t\t\tdefaultConfigurationName = Release;")
    out.append("\t\t};")
    out.append(f"\t\t{target_cfg_list} /* Build configuration list for PBXNativeTarget \"{APP}\" */ = {{")
    out.append("\t\t\tisa = XCConfigurationList;")
    out.append("\t\t\tbuildConfigurations = (")
    out.append(f"\t\t\t\t{target_debug} /* Debug */,")
    out.append(f"\t\t\t\t{target_release} /* Release */,")
    out.append("\t\t\t);")
    out.append("\t\t\tdefaultConfigurationIsVisible = 0;")
    out.append("\t\t\tdefaultConfigurationName = Release;")
    out.append("\t\t};")
    out.append("/* End XCConfigurationList section */")
    out.append("\t};")
    out.append(f"\trootObject = {project_id} /* Project object */;")
    out.append("}")
    out.append("")

    os.makedirs(PROJ, exist_ok=True)
    with open(os.path.join(PROJ, "project.pbxproj"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(out))

    # Shared scheme so `xcodebuild -scheme GvrcIOS` works out of the box
    os.makedirs(SCHEME_DIR, exist_ok=True)
    scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1500"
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
               BlueprintIdentifier = "{target_id}"
               BuildableName = "{APP}.app"
               BlueprintName = "{APP}"
               ReferencedContainer = "container:{APP}.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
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
            BlueprintIdentifier = "{target_id}"
            BuildableName = "{APP}.app"
            BlueprintName = "{APP}"
            ReferencedContainer = "container:{APP}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "{APP}.app"
            BlueprintName = "{APP}"
            ReferencedContainer = "container:{APP}.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
    with open(os.path.join(SCHEME_DIR, APP + ".xcscheme"), "w", encoding="utf-8", newline="\n") as f:
        f.write(scheme)

    print(f"generated {os.path.join(PROJ, 'project.pbxproj')} with {len(swift_files)} Swift files")
    for rel in swift_files:
        print("  ", rel)


if __name__ == "__main__":
    main()
