#!/bin/sh

set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
sdk_root="$project_root/Vendor/DiscordSocialSDK/discord_partner_sdk.xcframework"
sdk_plist="$sdk_root/Info.plist"
sdk_license="$project_root/Vendor/DiscordSocialSDK/License-Notices.txt"
base_spec="$project_root/project.yml"
discord_spec="$project_root/project.discord.yml"

discord_sdk_is_valid() {
    [ -s "$sdk_plist" ] || return 1
    [ -s "$sdk_license" ] || return 1
    /usr/bin/plutil -lint "$sdk_plist" >/dev/null 2>&1 || return 1

    libraries_json=$(
        /usr/bin/plutil -extract AvailableLibraries json -o - "$sdk_plist" 2>/dev/null
    ) || return 1

    /usr/bin/printf '%s' "$libraries_json" | /usr/bin/ruby -rjson -e '
        root = File.expand_path(ARGV.fetch(0))
        libraries = JSON.parse(STDIN.read)
        device = false
        simulator = false
        valid = libraries.is_a?(Array) && !libraries.empty?
        libraries.each do |library|
          identifier = library["LibraryIdentifier"]
          path = library["LibraryPath"]
          architectures = Array(library["SupportedArchitectures"])
          platform = library["SupportedPlatform"]
          variant = library["SupportedPlatformVariant"]
          next unless platform == "ios" && architectures.include?("arm64")
          next unless variant == "simulator" || variant.nil? || variant.empty?

          slice_ok = identifier.is_a?(String) && path.is_a?(String)
          next valid = false unless slice_ok

          slice_root = File.expand_path(File.join(root, identifier))
          library_path = File.expand_path(File.join(slice_root, path))
          slice_ok &&= slice_root.start_with?(root + File::SEPARATOR)
          slice_ok &&= library_path.start_with?(slice_root + File::SEPARATOR)

          if File.directory?(library_path) && File.extname(library_path) == ".framework"
            executable = File.join(
              library_path,
              File.basename(library_path, ".framework")
            )
            slice_ok &&= File.file?(executable) && File.size?(executable)
          else
            slice_ok &&= File.file?(library_path) && File.size?(library_path)
          end

          header_roots = []
          headers_path = library["HeadersPath"]
          if headers_path.is_a?(String)
            header_roots << File.expand_path(File.join(slice_root, headers_path))
          end
          header_roots << File.join(library_path, "Headers") if File.directory?(library_path)
          header_roots << File.join(slice_root, "Headers")
          has_header = header_roots.any? do |header_root|
            next false unless header_root.start_with?(slice_root + File::SEPARATOR)
            Dir.glob(File.join(header_root, "**", "discordpp.h")).any? do |header|
              File.file?(header) && File.size?(header)
            end
          end
          slice_ok &&= has_header
          valid &&= slice_ok

          if variant == "simulator"
            simulator ||= slice_ok
          elsif variant.nil? || variant.empty?
            device ||= slice_ok
          end
        end

        exit(valid && device && simulator ? 0 : 1)
    ' "$sdk_root"
}

discord_opt_in=${ENABLE_DISCORD_SDK:-0}
case "$discord_opt_in" in
    0)
        echo "Generating InnerTubeMusic.xcodeproj without Discord Social SDK support."
        specs="$base_spec"
        ;;
    1)
        if ! discord_sdk_is_valid; then
            echo "error: ENABLE_DISCORD_SDK=1 requires a complete Discord Social SDK and nonempty license notice." >&2
            echo "See Vendor/DiscordSocialSDK/README.md for the expected layout." >&2
            exit 1
        fi
        echo "Generating InnerTubeMusic.xcodeproj with Discord Social SDK support."
        specs="$discord_spec"
        ;;
    *)
        echo "error: ENABLE_DISCORD_SDK must be 0 or 1." >&2
        exit 2
        ;;
esac

exec xcodegen generate \
    --spec "$specs" \
    --project-root "$project_root" \
    --project "$project_root"
