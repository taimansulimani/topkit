# Run: ruby fastlane/test/app_previews_test.rb (no network; fakes App Store Connect)
require_relative "../app_previews"
require "minitest/autorun"
T = TopkitAppPreviews
class FakeApi
  attr_reader :sets, :events
  def initialize(sets, fail_on: nil, fail_stage: :upload) = (@sets = sets; @events = []; @fail_on = fail_on; @fail_stage = fail_stage; @n = 0)
  def preview_ids(s) = @sets[s].map(&:first)
  def upload(s, path)
    raise "ASC: set full" if @sets[s].size >= 3
    id = "new#{@n += 1}"
    @sets[s] << [id, File.basename(path)]
    @events << [:upload, File.basename(path)]
    raise "network" if @fail_on == File.basename(path) && @fail_stage == :upload
    id
  end
  def wait_until_processed(id)
    name = @sets.values.flatten(1).find { |i, _| i == id }&.last
    raise "FAILED" if @fail_on == name && @fail_stage == :process
  end
  def delete(id) = (@sets.each_value { |v| v.reject! { |i, _| i == id } }; @events << [:delete, id])
  def reorder(s, ids) = (@sets[s].sort_by! { |i, _| ids.index(i) }; @events << [:reorder])
end
V = ->(n, c) { T::LocalVideo.new(path: "/x/#{n}", name: n, checksum: c) }
L = ->(id, n, c) { T::LivePreview.new(id: id, name: n, checksum: c) }
LIVE3 = [L["o1","1.mp4","a"], L["o2","2.mp4","b"], L["o3","3.mp4","c"]]
def go(live, videos, **f)
  api = FakeApi.new({ "s" => live.map { |p| [p.id, p.name] } }, **f)
  steps = T.plan_set(live: live, videos: videos)
  err = begin; T.run_set(api: api, set_id: "s", steps: steps, log: ->(_) {}); nil; rescue => e; e; end
  [steps.map(&:action), api, err]
end
class PlanTest < Minitest::Test
  def test_unchanged_does_nothing
    a, api, e = go(LIVE3, [V["1.mp4","a"], V["2.mp4","b"], V["3.mp4","c"]])
    assert_nil e; assert_equal %i[keep keep keep], a; assert_empty api.events
  end
  def test_one_changed_in_full_set_makes_room_for_that_one_only
    a, api, e = go(LIVE3, [V["1.mp4","a"], V["2.mp4","B"], V["3.mp4","c"]])
    assert_nil e; assert_equal %i[keep keep make_room], a
    assert_equal [[:delete,"o2"],[:upload,"2.mp4"],[:reorder]], api.events
    assert_equal %w[o1 new1 o3], api.sets["s"].map(&:first)
  end
  def test_room_available_uploads_before_any_delete
    live = [L["o1","old.mp4","z"]]
    a, api, e = go(live, [V["1.mp4","a"], V["2.mp4","b"]])
    assert_nil e; assert_equal %i[upload upload delete], a
    assert_equal [[:upload,"1.mp4"],[:upload,"2.mp4"],[:delete,"o1"]], api.events.first(3)
    assert_equal %w[new1 new2], api.sets["s"].map(&:first)
  end
  def test_failed_upload_with_room_keeps_old_previews
    live = [L["o1","old.mp4","z"]]
    _, api, e = go(live, [V["1.mp4","a"], V["2.mp4","b"]], fail_on: "2.mp4", fail_stage: :process)
    assert_match(/2.mp4 failed/, e.message)
    assert_equal %w[o1 new1], api.sets["s"].map(&:first), "old kept, failed upload cleaned"
  end
  def test_failed_placeholder_is_cleaned_old_untouched
    live = [L["o1","old.mp4","z"]]
    _, api, e = go(live, [V["1.mp4","a"]], fail_on: "1.mp4", fail_stage: :upload)
    refute_nil e; assert_equal %w[o1], api.sets["s"].map(&:first)
  end
  def test_make_room_failure_says_so_and_stops
    _, api, e = go(LIVE3, [V["1.mp4","A"], V["2.mp4","B"], V["3.mp4","C"]], fail_on: "1.mp4", fail_stage: :process)
    assert_match(/one preview fewer/, e.message)
    assert_equal %w[o2 o3], api.sets["s"].map(&:first)
  end
  def test_all_new_full_set
    a, api, e = go(LIVE3, [V["1.mp4","A"], V["2.mp4","B"], V["3.mp4","C"]])
    assert_nil e; assert_equal %i[make_room make_room make_room], a
    assert_equal %w[new1 new2 new3], api.sets["s"].map(&:first)
  end
  def test_more_than_three_rejected
    assert_raises(RuntimeError) { T.plan_set(live: [], videos: 4.times.map { |i| V["#{i}", i.to_s] }) }
  end
  def test_fewer_videos_than_live_removes_extras_after
    a, api, e = go(LIVE3, [V["1.mp4","a"], V["4.mp4","d"]])
    assert_nil e; assert_equal %i[keep make_room delete], a
    assert_equal %w[o1 new1], api.sets["s"].map(&:first)
  end
  def test_marketing_version
    assert_match(/\A\d+(\.\d+)+\z/, T.marketing_version(File.expand_path("../../Topkit.xcodeproj/project.pbxproj", __dir__)))
  end
end
