# The black canvas, logo, headline and caption around every App Store screenshot
# and preview. Ported from ~/Projects/topkit feature videos/frame.py, which Tommy
# used for the 1.0 assets: same geometry, same HTML, rendered by headless Chrome.
#
# App Store Connect takes previews at 1920x1080 and screenshots at 16:10, so the
# design is expressed against a 1920-wide base and scaled by the canvas width; the
# content well takes the capture's aspect ratio.

require "cgi"
require "fileutils"
require "tmpdir"

module Media
  CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  LOGO = File.expand_path("~/Projects/topkitapp.com/images/topkit_logo.svg")
  CAPTURE_W = 5880 # the site videos, and the aspect of every capture
  CAPTURE_H = 3824
  PREVIEW = [1920, 1080].freeze
  SCREENSHOT = [2880, 1800].freeze

  class Layout
    attr_reader :w, :h, :pad, :head_top, :head_h, :headline_top, :logo, :logo_r, :logo_img,
                :brand_fs, :brand_gap, :fs, :gap, :content_w, :content_h, :content_x, :content_y

    def initialize(canvas)
      @w, @h = canvas
      k = @w / 1920.0
      s = ->(v) { (v * k).round }
      @pad = s.(48)
      @head_top = s.(44)
      @head_h = s.(48)
      # The headline sits 2 base px lower than the brand: the wordmark is 26px and
      # the headline 22px, so centring alone leaves it off the wordmark's baseline.
      @headline_top = s.(46)
      @logo = s.(48)
      @logo_r = s.(12)
      @logo_img = s.(28)
      @brand_fs = s.(26)
      @brand_gap = s.(16)
      @fs = s.(22)
      @gap = s.(48)
      # The well keeps the same share of the canvas width at every aspect ratio.
      @content_w = (@w * 1390 / 1920.0).round
      @content_h = (@content_w * CAPTURE_H / CAPTURE_W.to_f).round
      @content_x = (@w - @content_w) / 2
      @content_y = @head_top * 2 + @head_h
    end
  end

  # The 1.0 frames were rendered with only the regular Source Sans 3 file present:
  # every 600-weight line (wordmark, headline) fell back to Chrome's sans-serif,
  # Helvetica. That is the look on the store, so keep it.
  BOLD_FAMILY = "Helvetica, sans-serif"

  def self.frame_html(l, title, desc)
    <<~HTML
      <!DOCTYPE html>
      <html lang="en-GB">
      <head>
        <meta charset="utf-8">
        <link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Source+Sans+3:wght@400&display=block">
        <style>
          * { box-sizing: border-box; margin: 0; padding: 0; }
          html, body {
            width: #{l.w}px; height: #{l.h}px; overflow: hidden;
            font-family: "Source Sans 3", "Source Sans Pro", sans-serif;
            -webkit-font-smoothing: antialiased;
            background: linear-gradient(180deg, #121212 0%, #080808 50%, #000 100%);
            color: #fff;
          }
          .brand, .headline { position: absolute; top: #{l.head_top}px; height: #{l.head_h}px; display: flex; align-items: center; }
          .brand { left: #{l.pad}px; gap: #{l.brand_gap}px; }
          .logo-icon { width: #{l.logo}px; height: #{l.logo}px; border-radius: #{l.logo_r}px; background: #fff;
                       display: flex; align-items: center; justify-content: center; flex-shrink: 0; }
          .logo-icon img { width: #{l.logo_img}px; height: auto; }
          .logo-name { font-family: #{BOLD_FAMILY}; font-weight: 600; font-size: #{l.brand_fs}px; line-height: 1; }
          .headline { top: #{l.headline_top}px; left: #{l.content_x}px; gap: #{l.gap}px; max-width: #{l.content_w}px; }
          .title { font-family: #{BOLD_FAMILY}; font-size: #{l.fs}px; font-weight: 600; line-height: 1; color: #fff; white-space: nowrap; flex-shrink: 0; }
          .desc { font-size: #{l.fs}px; font-weight: 400; line-height: 1; color: #b0b0b0; white-space: nowrap;
                  overflow: hidden; text-overflow: ellipsis; }
          .content { position: absolute; left: #{l.content_x}px; top: #{l.content_y}px;
                     width: #{l.content_w}px; height: #{l.content_h}px; background: #000; }
        </style>
      </head>
      <body>
        <div class="brand">
          <div class="logo-icon"><img src="file://#{LOGO}" alt=""></div>
          <span class="logo-name">Topkit</span>
        </div>
        <div class="headline">
          <h1 class="title">#{CGI.escapeHTML(title)}</h1>
          <p class="desc">#{CGI.escapeHTML(desc)}</p>
        </div>
        <div class="content"></div>
      </body>
      </html>
    HTML
  end

  # Render the frame to a PNG with the content well left black.
  def self.build_frame(layout, title, desc, png)
    FileUtils.mkdir_p(File.dirname(png))
    Dir.mktmpdir("topkit-frame") do |dir|
      html = File.join(dir, "frame.html")
      File.write(html, frame_html(layout, title, desc))
      ok = system(CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run",
                  "--user-data-dir=#{dir}/profile", "--allow-file-access-from-files",
                  "--virtual-time-budget=5000", "--window-size=#{layout.w},#{layout.h}",
                  "--screenshot=#{png}", "file://#{html}", %i[out err] => File::NULL)
      raise "chrome failed rendering #{png}" unless ok && File.size?(png)
    end
    png
  end
end
