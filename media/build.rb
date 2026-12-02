#!/usr/bin/env ruby
# frozen_string_literal: true

# One command to remake Topkit's App Store screenshots and previews, site videos
# and README GIFs.
#
#   media/build.rb                       # every footage id, from its last capture
#   media/build.rb record-annotated      # one
#   media/build.rb record-annotated --capture     # film it again in the VM first
#   media/build.rb record-annotated --reference   # from Tommy's Reframed project
#   media/build.rb ... --install         # copy results into place (see below)
#
# Each footage id has a scene file, media/scenes/<id>.yaml: the shots to film, and
# for each shot its zoom. Steps:
#
#   1. capture  media/stage/film.rb runs the scene in the headless macOS VM and
#               writes media/out/<id>/raw/<shot>.mp4 + <shot>.pointer.json
#   2. edit     cuts and zooms from the scene -> media/out/<id>/edit.json
#               (or --reference: Tommy's own edit, media/reference/<id>.edit.json)
#   3. compose  media/tools/compose.swift: cuts, zooms, pointer, click rings
#   4. deliver  site video (5880x3824 HEVC), App Store preview (1920x1080 in the
#               frame, silent AAC track), README GIF (720x468, 10 fps), App Store
#               screenshot (2880x1800, a frame of the footage in the frame)
#
# Results stay in media/out/<id>/ until --install copies them to
# fastlane/app-previews/<locale>, fastlane/screenshots/<locale> (en-GB and
# en-US), docs/gifs and ~/Projects/topkitapp.com/media.

require "fileutils"
require "json"
require "optparse"
require "yaml"
require_relative "lib/frame"

ROOT = File.expand_path("..", __dir__)
MEDIA = File.join(ROOT, "media")
OUT = File.join(MEDIA, "out")
BUILD = File.join(MEDIA, ".build")
SITE = File.expand_path("~/Projects/topkitapp.com")
LOCALES = %w[en-GB en-US].freeze

opts = { capture: false, reference: false, install: false, only: nil }
OptionParser.new do |o|
  o.banner = "Usage: media/build.rb [ID...] [--capture] [--reference] [--install] [--only site,preview,gif,screenshot]"
  o.on("--capture", "Film the scene in the VM first") { opts[:capture] = true }
  o.on("--reference", "Use Tommy's Reframed edit and raw clips instead of a new capture") { opts[:reference] = true }
  o.on("--install", "Copy results into fastlane/, docs/gifs and the site repo") { opts[:install] = true }
  o.on("--only LIST", "Only these outputs") { |v| opts[:only] = v.split(",") }
end.parse!

def sh(*cmd)
  puts "  $ #{cmd.join(' ')[0, 160]}"
  system(*cmd) || abort("failed: #{cmd.first}")
end

def scenes
  Dir[File.join(MEDIA, "scenes", "*.yaml")].sort.map { |f| YAML.safe_load(File.read(f)).merge("file" => f) }
end

def swift_tool(name)
  bin = File.join(BUILD, name)
  src = File.join(MEDIA, "tools", "#{name}.swift")
  if !File.exist?(bin) || File.mtime(bin) < File.mtime(src)
    FileUtils.mkdir_p(BUILD)
    sh("swiftc", "-O", "-o", bin, src)
  end
  bin
end

# The macOS pointer images are Apple's artwork, so they are not in the repo: they
# are drawn from this Mac's system cursors at build time.
def cursors_dir
  dir = File.join(BUILD, "cursors")
  sh(swift_tool("export_cursors"), dir) unless File.exist?(File.join(dir, "cursors.json"))
  dir
end

def compose_binary
  swift_tool("compose")
end

# Cuts and zooms from the scene file. Each shot is one capture, butted to the next
# with a hard cut like Tommy's edits; a shot's zoom eases in over `zoom.ease`
# seconds starting `zoom.at` seconds into the shot, holds, and cuts back to full
# frame at the shot's end (Reframed's 4-keyframe region with a hard cut out).
def edit_from_scene(scene, raw_dir)
  clips = []
  keys = []
  t = 0.0
  scene.fetch("shots").each do |shot|
    name = shot.fetch("name")
    # film.rb writes when the shot's first step started, in capture seconds
    t0 = JSON.parse(File.read(File.join(raw_dir, "#{name}.timing.json"))).fetch("steps_start")
    use_from, use_to = shot.fetch("use")
    from = t0 + use_from
    to = t0 + use_to
    len = to - from
    clips << { "src" => "raw/#{name}.mp4", "pointer" => "raw/#{name}.pointer.json",
               "start" => t.round(4), "end" => (t + len).round(4), "src_in" => from.round(4) }
    if (z = shot["zoom"])
      cx, cy = z.fetch("centre")
      level = z.fetch("level")
      zin = t + z.fetch("at", 0.0)
      ease = z.fetch("ease", 0.5)
      follow = z.fetch("follow", false)
      keys << { "t" => zin.round(4), "level" => 1, "cx" => cx, "cy" => cy, "follow" => follow }
      keys << { "t" => (zin + ease).round(4), "level" => level, "cx" => cx, "cy" => cy, "follow" => follow }
      if (out_at = z["out"]) # an eased zoom out inside the shot
        keys << { "t" => (t + out_at).round(4), "level" => level, "cx" => cx, "cy" => cy, "follow" => follow }
        keys << { "t" => (t + out_at + ease).round(4), "level" => 1, "cx" => cx, "cy" => cy, "follow" => follow }
      else
        keys << { "t" => (t + len).round(4), "level" => level, "cx" => cx, "cy" => cy, "follow" => follow }
        keys << { "t" => (t + len).round(4), "level" => 1, "cx" => cx, "cy" => cy, "follow" => follow }
      end
    end
    t += len
  end
  c = scene.fetch("cursor", {})
  {
    "fps" => scene.fetch("fps", 30),
    "size" => [Media::CAPTURE_W, Media::CAPTURE_H],
    "duration" => t.round(4),
    "cursor" => { "show" => true, "size" => c.fetch("size", 88), "show_clicks" => true,
                  "click_size" => c.fetch("click_size", 120), "click_color" => c.fetch("click_color", [0, 0, 0]) },
    "zoom" => { "follow_default" => false, "keyframes" => keys },
    "clips" => clips,
  }
end

def preview(src, frame, out, layout)
  sh("ffmpeg", "-v", "error", "-y", "-i", src, "-loop", "1", "-framerate", "30", "-i", frame,
     "-f", "lavfi", "-i", "anullsrc=channel_layout=stereo:sample_rate=48000",
     "-filter_complex",
     "[0:v]fps=30,scale=#{layout.content_w}:#{layout.content_h}:force_original_aspect_ratio=decrease:flags=lanczos," \
     "pad=#{layout.content_w}:#{layout.content_h}:(ow-iw)/2:(oh-ih)/2:black,setsar=1[vid];" \
     "[1:v][vid]overlay=#{layout.content_x}:#{layout.content_y}:format=auto:shortest=1[out]",
     "-map", "[out]", "-map", "2:a", "-shortest",
     # App Store Connect rejects a preview without audio; Apple asks for AAC 256 kbps
     # stereo, and only AudioToolbox honours a real CBR rate for silence.
     "-c:a", "aac_at", "-aac_at_mode", "cbr", "-b:a", "256k", "-ar", "48000", "-ac", "2",
     # H.264 High, 30 fps, pinned at 11 Mbps (Apple asks for 10-12).
     "-c:v", "libx264", "-profile:v", "high", "-pix_fmt", "yuv420p",
     "-b:v", "11M", "-minrate", "11M", "-maxrate", "11M", "-bufsize", "22M",
     "-x264-params", "nal-hrd=cbr:force-cfr=1", "-r", "30", "-movflags", "+faststart", out)
end

# One palette for the whole clip, ordered dither: closest to the 1.0 GIFs (SSIM
# 0.986 when made from the same video) at a similar size.
def gif(src, out)
  palette = "#{out}.palette.png"
  sh("ffmpeg", "-v", "error", "-y", "-i", src, "-vf", "fps=10,scale=720:-2:flags=lanczos,palettegen=stats_mode=diff", palette)
  sh("ffmpeg", "-v", "error", "-y", "-i", src, "-i", palette, "-lavfi",
     "fps=10,scale=720:-2:flags=lanczos[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle", out)
  FileUtils.rm_f(palette)
end

def screenshot(src, poster, frame, out, layout)
  content = "#{out}.content.png"
  sh("ffmpeg", "-v", "error", "-y", "-i", src, "-vf",
     "select=eq(n\\,#{poster}),scale=#{layout.content_w}:#{layout.content_h}:flags=lanczos",
     "-frames:v", "1", "-update", "1", content)
  sh("magick", frame, "(", content, ")", "-geometry", "+#{layout.content_x}+#{layout.content_y}", "-composite",
     "-alpha", "remove", "-alpha", "off", out)
  FileUtils.rm_f(content)
end

wanted = ARGV.empty? ? scenes.map { |s| s["id"] } : ARGV
all = scenes.to_h { |s| [s["id"], s] }
wanted.each do |id|
  scene = all[id] || abort("no scene media/scenes/#{id}.yaml (have: #{all.keys.join(', ')})")
  dir = File.join(OUT, id)
  FileUtils.mkdir_p(dir)
  puts "== #{id}"
  only = ->(k) { opts[:only].nil? || opts[:only].include?(k) }

  edit_path = File.join(dir, "edit.json")
  if opts[:reference]
    FileUtils.cp(File.join(MEDIA, "reference", "#{id}.edit.json"), edit_path)
  else
    sh(File.join(MEDIA, "stage", "film.rb"), scene["file"], File.join(dir, "raw")) if opts[:capture]
    raw = File.join(dir, "raw")
    abort("no capture in #{raw}: run with --capture") unless Dir.exist?(raw)
    File.write(edit_path, JSON.pretty_generate(edit_from_scene(scene, raw)) + "\n")
  end

  d = scene.fetch("deliver")
  composed = File.join(dir, "composed.mp4")
  # The composed master is the site video itself: 5880x3824 HEVC like the 1.0 files.
  sh(compose_binary, edit_path, composed, "--codec", "hevc", "--cursors", cursors_dir)

  pv = Media::Layout.new(Media::PREVIEW)
  ss = Media::Layout.new(Media::SCREENSHOT)
  results = {}
  results[:site] = composed if d["site"]
  if d["preview"] && only.("preview")
    frame = Media.build_frame(pv, scene["title"], scene["caption"], File.join(dir, "frame-preview.png"))
    preview(composed, frame, results[:preview] = File.join(dir, d["preview"]), pv)
  end
  if d["gif"] && only.("gif")
    gif(composed, results[:gif] = File.join(dir, d["gif"]))
  end
  if d["screenshot"] && only.("screenshot")
    frame = Media.build_frame(ss, scene["title"], scene["caption"], File.join(dir, "frame-screenshot.png"))
    screenshot(composed, d.fetch("poster"), frame, results[:screenshot] = File.join(dir, d["screenshot"]), ss)
  end

  next unless opts[:install]

  LOCALES.each do |loc|
    if results[:preview]
      FileUtils.mkdir_p(File.join(ROOT, "fastlane/app-previews", loc))
      FileUtils.cp(results[:preview], File.join(ROOT, "fastlane/app-previews", loc, d["preview"]))
    end
    if results[:screenshot]
      FileUtils.mkdir_p(File.join(ROOT, "fastlane/screenshots", loc))
      FileUtils.cp(results[:screenshot], File.join(ROOT, "fastlane/screenshots", loc, d["screenshot"]))
    end
  end
  FileUtils.cp(results[:gif], File.join(ROOT, "docs/gifs", d["gif"])) if results[:gif]
  FileUtils.cp(results[:site], File.join(SITE, "media", d["site"])) if results[:site] && only.("site")
  puts "  installed #{results.keys.join(', ')}"
end
