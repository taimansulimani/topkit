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
#   1. capture  media/stage/film.rb runs the scene in the headless macOS VM as one
#               take: media/out/<id>/raw/capture.mp4, capture.pointer.json and
#               timing.json (when each shot's steps start)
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
# The site repo, or a worktree of it on a branch (TOPKIT_SITE).
SITE = File.expand_path(ENV.fetch("TOPKIT_SITE", "~/Projects/topkitapp.com"))
LOCALES = %w[en-GB en-US].freeze
# fastlane/screenshots and fastlane/app-previews are gitignored and live only in
# the main checkout, where the release lanes run: install there even from a worktree.
STORE_ROOT = File.dirname(`git -C "#{ROOT}" rev-parse --path-format=absolute --git-common-dir`.strip)
# The files a remake replaces are copied here once, before the first install.
STORE_BACKUP = File.expand_path("~/Projects/topkit feature videos/store-media-1.0-backup")

opts = { capture: false, reference: false, install: false, only: nil }
OptionParser.new do |o|
  o.banner = "Usage: media/build.rb [ID...] [--capture] [--reference] [--install] [--only site,preview,gif,screenshot]"
  o.on("--capture", "Film the scene in the VM first") { opts[:capture] = true }
  o.on("--reference", "Use Tommy's Reframed edit and raw clips instead of a new capture") { opts[:reference] = true }
  o.on("--install", "Copy results into fastlane/ (main checkout), docs/gifs and the site repo (on a branch)") { opts[:install] = true }
  o.on("--only LIST", "Only these outputs") { |v| opts[:only] = v.split(",") }
end.parse!

def sh(*cmd)
  puts "  $ #{cmd.join(' ')[0, 160]}"
  system(*cmd) || abort("failed: #{cmd.first}")
end

# Copies a built store file into the main checkout's fastlane folder, backing up
# the file it replaces the first time.
def install_store(src, kind, loc, name)
  dest = File.join(STORE_ROOT, "fastlane", kind, loc, name)
  backup = File.join(STORE_BACKUP, kind, loc, name)
  if File.exist?(dest) && !File.exist?(backup)
    FileUtils.mkdir_p(File.dirname(backup))
    FileUtils.cp(dest, backup)
  end
  FileUtils.mkdir_p(File.dirname(dest))
  FileUtils.cp(src, dest)
end

# Site videos go onto a branch of the site repo, never main (main deploys).
def install_site(src, name)
  branch = `git -C "#{SITE}" branch --show-current`.strip
  abort("#{SITE} is on #{branch}: check out a branch for the new media first (main auto-deploys)") if %w[main master].include?(branch)
  FileUtils.cp(src, File.join(SITE, "media", name))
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
  # film.rb writes when each shot's steps started, in capture seconds
  timing = JSON.parse(File.read(File.join(raw_dir, "timing.json")))
  scene.fetch("shots").each do |shot|
    name = shot.fetch("name")
    t0 = timing.fetch("shots").fetch(name)
    use_from, use_to = shot.fetch("use")
    from = t0 + use_from
    to = t0 + use_to
    len = to - from
    clips << { "src" => "raw/#{timing.fetch('video')}", "pointer" => "raw/#{timing.fetch('pointer')}",
               "start" => t.round(4), "end" => (t + len).round(4), "src_in" => from.round(4) }
    clips.last["cursor"] = false if shot["cursor"] == false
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
    "cursor" => { "show" => true, "size" => c.fetch("size", 88), "show_clicks" => c.fetch("show_clicks", true),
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

# The site hero (tk_hero.mp4): the hand-drawn "hello" clip (`intro`, the site's
# tk_draw.mp4, not a Topkit capture) cross-fading into the Annotate take filmed
# over its last frame, at the site's 1470 x 956, 60 fps H.264. As in Tommy's
# 1.0 cut, the Annotate toolbar (and its context bar) is lifted `lift` px clear
# of the page's bottom edge, the gap it leaves filled with the empty band above,
# and the screen-recording dot is painted out (`paint_out`, boxes in px).
def hero(src, h, out)
  intro = File.expand_path(h.fetch("intro"))
  xfade = h.fetch("crossfade", 0.38)
  lift = h.fetch("lift", 100)
  band_y, band_h = h.fetch("band", [870, 86])
  probe = ->(f) { `ffprobe -v error -show_entries format=duration -of csv=p=0 "#{f}"`.to_f }
  idur = probe.(intro)
  fade = h.fetch("fade_out", 0.1) # the take ends on a short fade to black, closing the loop
  sdur = probe.(src)
  # Painted black, as in 1.0: the screen-recording dot top right.
  boxes = h.fetch("paint_out", []).map { |x, y, w, hh| "drawbox=x=#{x}:y=#{y}:w=#{w}:h=#{hh}:color=black:t=fill," }.join
  sh("ffmpeg", "-v", "error", "-y", "-i", intro, "-i", src, "-filter_complex",
     "[0:v]fps=60,scale=1470:956:flags=lanczos,format=yuv420p,setsar=1[a];" \
     "[1:v]fps=60,scale=1470:956:flags=lanczos,format=yuv420p,setsar=1," \
     "fade=t=out:st=#{(sdur - fade).round(3)}:d=#{fade}," \
     "#{boxes}split=3[m][b][g];" \
     "[b]crop=1470:#{band_h}:0:#{band_y}[band];[g]crop=1470:#{band_h}:0:#{band_y - band_h}[gap];" \
     "[m][gap]overlay=0:#{band_y}[m2];[m2][band]overlay=0:#{band_y - lift}[t];" \
     "[a][t]xfade=transition=fade:duration=#{xfade}:offset=#{(idur - xfade).round(3)}[out]",
     "-map", "[out]", "-an", "-c:v", "libx264", "-preset", "slow", "-crf", "24", "-pix_fmt", "yuv420p",
     "-r", "60", "-movflags", "+faststart", out)
end

# A stills scene (App Store screenshot 4): two window captures fanned over a
# desktop frame, laid out like Tommy's 1.0 build_screenshot_4.py: `back` at the
# bottom left, `front` up and to the right; each window `width` of the screen
# wide, the pair centred under the menu bar.
def stills_screenshot(scene, dir, frame, out, layout)
  l = scene.fetch("layout")
  d = l.fetch("desktop") # {from: SCENE, frame: N}: that scene's composed frame
  desk = File.join(dir, "desktop.png")
  sh("ffmpeg", "-v", "error", "-y", "-i", File.join(OUT, d.fetch("from"), "composed.mp4"), "-vf",
     "select=eq(n\\,#{d.fetch('frame', 0)}),scale=#{layout.content_w}:#{layout.content_h}:flags=lanczos",
     "-frames:v", "1", "-update", "1", desk)
  raw = File.join(dir, "raw")
  # The window inside each capture: where its pixels are opaque (the rest is shadow).
  rect = lambda do |png|
    g = `magick "#{png}" -alpha extract -threshold 99% -format "%@" info:`.strip
    w, h, x, y = g.scan(/\d+/).map(&:to_i)
    [x, y, w, h]
  end
  back = File.join(raw, "#{l.fetch('back')}.png")
  front = File.join(raw, "#{l.fetch('front')}.png")
  bx, by, bw, = rect.(back)
  scale = layout.content_w * l.fetch("width", 0.359) / bw
  ww = (bw * scale).round
  wh = (rect.(back)[3] * scale).round
  fan_x = (ww * l.fetch("fan", [0.573, 0.218])[0]).round
  fan_y = (wh * l.fetch("fan", [0.573, 0.218])[1]).round
  menu_h = (layout.content_h * 24.0 / 956).round # the 24 pt menu bar of the 1470 x 956 screen
  back_x = layout.content_x + (layout.content_w - (ww + fan_x)) / 2
  front_x = back_x + fan_x
  front_y = layout.content_y + menu_h + (layout.content_h - menu_h - (wh + fan_y)) / 2
  back_y = front_y + fan_y
  cmd = ["magick", frame, "(", desk, ")", "-geometry", "+#{layout.content_x}+#{layout.content_y}", "-composite"]
  [[back, back_x, back_y], [front, front_x, front_y]].each do |png, x, y|
    ix, iy, = rect.(png)
    w0 = `magick identify -format "%w %h" "#{png}"`.split.map(&:to_i)
    cmd += ["(", png, "-resize", "#{(w0[0] * scale).round}x#{(w0[1] * scale).round}!", ")",
            "-geometry", "+#{x - (ix * scale).round}+#{y - (iy * scale).round}", "-composite"]
  end
  sh(*cmd, "-alpha", "remove", "-alpha", "off", out)
end

wanted = ARGV.empty? ? scenes.map { |s| s["id"] } : ARGV
all = scenes.to_h { |s| [s["id"], s] }
wanted.each do |id|
  scene = all[id] || abort("no scene media/scenes/#{id}.yaml (have: #{all.keys.join(', ')})")
  dir = File.join(OUT, id)
  FileUtils.mkdir_p(dir)
  puts "== #{id}"
  only = ->(k) { opts[:only].nil? || opts[:only].include?(k) }

  if scene["stills"]
    sh(File.join(MEDIA, "stage", "film.rb"), scene["file"], File.join(dir, "raw")) if opts[:capture]
    d = scene.fetch("deliver")
    ss = Media::Layout.new(Media::SCREENSHOT)
    frame = Media.build_frame(ss, scene["title"], scene["caption"], File.join(dir, "frame-screenshot.png"))
    shot = File.join(dir, d.fetch("screenshot"))
    stills_screenshot(scene, dir, frame, shot, ss)
    if opts[:install]
      LOCALES.each { |loc| install_store(shot, "screenshots", loc, d["screenshot"]) }
      puts "  installed screenshot"
    end
    next
  end

  edit_path = File.join(dir, "edit.json")
  if opts[:reference]
    FileUtils.cp(File.join(MEDIA, "reference", "#{id}.edit.json"), edit_path)
  else
    sh(File.join(MEDIA, "stage", "film.rb"), scene["file"], File.join(dir, "raw")) if opts[:capture]
    raw = File.join(dir, "raw")
    abort("no capture in #{raw}: run with --capture") unless Dir.exist?(raw)
    edit = JSON.pretty_generate(edit_from_scene(scene, raw)) + "\n"
    File.write(edit_path, edit) unless File.exist?(edit_path) && File.read(edit_path) == edit
  end

  d = scene.fetch("deliver")
  composed = File.join(dir, "composed.mp4")
  # The composed master is the site video itself: 5880x3824 HEVC like the 1.0 files.
  # Composing takes minutes: skip it when the edit, the capture and the tool are
  # older than the composed file.
  inputs = [edit_path, File.join(MEDIA, "tools", "compose.swift")] + Dir[File.join(dir, "raw", "*")]
  unless File.exist?(composed) && inputs.all? { |f| File.mtime(f) <= File.mtime(composed) }
    sh(compose_binary, edit_path, composed, "--codec", "hevc", "--cursors", cursors_dir)
  end

  pv = Media::Layout.new(Media::PREVIEW)
  ss = Media::Layout.new(Media::SCREENSHOT)
  results = {}
  results[:site] = composed if d["site"]
  if d["hero"] && only.("site")
    hero(composed, d["hero"], results[:site] = File.join(dir, d["hero"].fetch("file")))
    d = d.merge("site" => d["hero"].fetch("file"))
  end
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
    install_store(results[:preview], "app-previews", loc, d["preview"]) if results[:preview]
    install_store(results[:screenshot], "screenshots", loc, d["screenshot"]) if results[:screenshot]
  end
  FileUtils.cp(results[:gif], File.join(ROOT, "docs/gifs", d["gif"])) if results[:gif]
  install_site(results[:site], d["site"]) if results[:site] && only.("site")
  puts "  installed #{results.keys.join(', ')}"
end
