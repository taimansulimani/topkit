#!/usr/bin/env ruby
# frozen_string_literal: true

# Side-by-side sheet of an old and a new video (or image) at the same timestamps:
# old on the left, new on the right, one row per timestamp.
#
#   media/tools/compare.rb OLD NEW SHEET.png [--every 1.5] [--width 720]
#   media/tools/compare.rb OLD.png NEW.png SHEET.png
#   media/tools/compare.rb OLD NEW SHEET.png --shots OLD_EDIT.json,NEW_EDIT.json[,SKIP...]
#
# --shots lines the two up shot by shot instead (when the new edit has shots the
# old one lacks): for each clip in the old edit and the matching clip in the new
# one, a frame just after it starts and just before it ends. SKIP lists new clip
# numbers (0-based) with no old counterpart; they get a row of their own.

require "fileutils"
require "json"
require "optparse"
require "tmpdir"

opts = { every: 1.5, width: 720 }
OptionParser.new do |o|
  o.on("--every S", Float) { |v| opts[:every] = v }
  o.on("--width W", Integer) { |v| opts[:width] = v }
  o.on("--shots LIST") { |v| opts[:shots] = v.split(",") }
end.parse!
old, new, sheet = ARGV
abort("usage: compare.rb OLD NEW SHEET.png [--every S] [--width W]") unless sheet

def duration(f)
  `ffprobe -v error -show_entries format=duration -of csv=p=0 "#{f}"`.to_f
end

def grab(src, t, w, out)
  args = ["ffmpeg", "-v", "error", "-y"]
  args += ["-ss", format("%.3f", t)] if t
  args += ["-i", src, "-frames:v", "1", "-vf", "scale=#{w}:-2:flags=lanczos", "-update", "1", out]
  system(*args) || abort("ffmpeg failed on #{src}")
end

image = ->(f) { f =~ /\.(png|jpe?g)\z/i }
Dir.mktmpdir("compare") do |dir|
  rows = []
  times = if image.(old) && image.(new)
            [nil]
          else
            len = [duration(old), duration(new)].min
            (0..((len - 0.05) / opts[:every]).floor).map { |i| (i * opts[:every]).round(2) }
          end
  # Pairs of [old time or nil, new time or nil, label].
  pairs = times.map { |t| [t, t, t ? format("%.2f s", t) : ""] }
  if opts[:shots]
    clips = ->(f) { JSON.parse(File.read(f))["clips"].map { |c| [c["start"], c["end"]] } }
    olds = clips.(opts[:shots][0])
    news = clips.(opts[:shots][1])
    skip = opts[:shots][2..].map(&:to_i)
    pairs = []
    news.each_index.reject { |j| skip.include?(j) }.zip(olds).each_with_index do |(j, o), k|
      n = news[j]
      [[0.3, "start"], [-0.3, "end"]].each do |d, at|
        ot = o && (d.positive? ? o[0] + d : o[1] + d)
        nt = d.positive? ? n[0] + d : n[1] + d
        pairs << [ot, nt, format("shot %d %s: old %s, new %.2f s", k + 1, at, ot ? format("%.2f s", ot) : "none", nt)]
      end
    end
    skip.each do |j|
      n = news[j]
      at = pairs.index { |_, nt, _| nt && nt > n[0] } || pairs.size
      ins = [[nil, n[0] + 0.3, format("new shot: %.2f s", n[0] + 0.3)],
             [nil, (n[0] + n[1]) / 2, format("new shot: %.2f s", (n[0] + n[1]) / 2)],
             [nil, n[1] - 0.3, format("new shot: %.2f s", n[1] - 0.3)]]
      pairs.insert(at, *ins)
    end
  end
  pairs.each_with_index do |(ot, nt, label), i|
    a = File.join(dir, "a#{i}.png")
    b = File.join(dir, "b#{i}.png")
    if ot || !opts[:shots]
      grab(old, ot, opts[:width], a)
    else
      grab(new, nt, opts[:width], a)
      system("magick", a, "-fill", "#222", "-colorize", "100", a) # no old frame
    end
    grab(new, nt, opts[:width], b)
    row = File.join(dir, format("r%03d.png", i))
    system("magick", a, b, "-background", "#222", "-splice", "8x0", "+append", "-chop", "8x0",
           "-gravity", "northwest", "-background", "#222", "-splice", "0x28",
           "-fill", "#ddd", "-font", "/System/Library/Fonts/SFNS.ttf", "-pointsize", "18",
           "-annotate", "+6+4", "#{label}   old (left)  |  new (right)", row) || abort("magick failed")
    rows << row
  end
  FileUtils.mkdir_p(File.dirname(File.expand_path(sheet)))
  system("magick", *rows, "-background", "#222", "-append", sheet) || abort("magick failed")
end
puts sheet
