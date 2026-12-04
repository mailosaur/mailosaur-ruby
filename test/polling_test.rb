require 'mailosaur'
require 'test/unit'

module Mailosaur
  class PollingTest < Test::Unit::TestCase
    MAX_REQUESTS = 20
    EMPTY = [200, { 'items' => [] }.to_json].freeze
    MATCH = [200, { 'items' => [{ 'id' => 'message1', 'received' => '2026-01-01T00:00:00Z' }] }.to_json].freeze
    IMAGE = "\x89PNG\r\n\x1A\n".b.freeze
    PENDING = [202, ''].freeze
    READY = [200, IMAGE].freeze

    def setup
      @waits = []
      @requests = 0
    end

    def fake_connection(method, path, header, script)
      stubs = Faraday::Adapter::Test::Stubs.new
      stubs.public_send(method, path) do
        @requests += 1
        flunk("The fake API received more than #{MAX_REQUESTS} requests, so polling did not stop") if @requests > MAX_REQUESTS
        status, body, own_header = script[[@requests - 1, script.length - 1].min]
        delay = own_header || header
        [status, delay ? { 'x-ms-delay' => delay } : {}, body]
      end
      Faraday.new('https://mailosaur.com/') { |f| f.adapter :test, stubs }
    end

    def with_fake_time(operations)
      waits = @waits
      clock = 0.0
      operations.define_singleton_method(:sleep) do |seconds|
        waits << (seconds * 1000).round
        clock += seconds
      end
      operations.define_singleton_method(:now) { clock }
      operations
    end

    def handle_http_error
      ->(response) { raise "Unexpected HTTP status #{response.status}" }
    end

    def search(header, script, timeout: 60_000, error_on_timeout: true)
      conn = fake_connection(:post, '/api/messages/search', header, script)
      messages = with_fake_time(Messages.new(conn, handle_http_error))
      messages.search('abcd1234', Models::SearchCriteria.new, timeout: timeout, error_on_timeout: error_on_timeout)
    end

    def get_preview(header, script)
      conn = fake_connection(:get, '/api/files/screenshots/preview1', header, script)
      files = with_fake_time(Files.new(conn, handle_http_error))
      files.get_preview('preview1')
    end

    def error_type
      yield
      nil
    rescue MailosaurError => e
      e.error_type
    end

    test 'search waits 1000 ms when there is no delay header' do
      result = search(nil, [EMPTY, MATCH])
      assert_equal([1000], @waits)
      assert_equal(2, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search waits a sub-second delay as given' do
      result = search('500', [EMPTY, MATCH])
      assert_equal([500], @waits)
      assert_equal(2, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search waits a delay over one second as given' do
      result = search('1500', [EMPTY, MATCH])
      assert_equal([1500], @waits)
      assert_equal(2, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search uses each listed delay in turn, then repeats the last' do
      result = search('1000,2000,3000', [EMPTY, EMPTY, EMPTY, EMPTY, MATCH])
      assert_equal([1000, 2000, 3000, 3000], @waits)
      assert_equal(5, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search stops before a wait that would pass the timeout' do
      result = search('1000,2000,3000', [EMPTY], timeout: 5000, error_on_timeout: false)
      assert_equal([1000, 2000], @waits)
      assert_equal(3, @requests)
      assert_equal([], result.items)
    end

    test 'search throws a timeout error when nothing matches in time' do
      type = error_type { search('1000,2000,3000', [EMPTY], timeout: 5000) }
      assert_equal([1000, 2000], @waits)
      assert_equal(3, @requests)
      assert_equal('search_timeout', type)
    end

    test 'search treats a delay that is not a number as 1000 ms' do
      result = search('abc,,+500,-500,1500', [EMPTY, EMPTY, EMPTY, EMPTY, EMPTY, MATCH])
      assert_equal([1000, 1000, 1000, 1000, 1500], @waits)
      assert_equal(6, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'search still waits when the wait ends exactly at the timeout' do
      result = search('1000,2000,3000', [EMPTY], timeout: 6000, error_on_timeout: false)
      assert_equal([1000, 2000, 3000], @waits)
      assert_equal(4, @requests)
      assert_equal([], result.items)
    end

    test 'search measures elapsed time in milliseconds' do
      result = search('700,1500', [EMPTY], timeout: 2000, error_on_timeout: false)
      assert_equal([700], @waits)
      assert_equal(2, @requests)
      assert_equal([], result.items)
    end

    test 'search reads the delay from the latest response' do
      result = search(nil, [EMPTY + ['500'], EMPTY + ['1500'], MATCH])
      assert_equal([500, 1500], @waits)
      assert_equal(3, @requests)
      assert_equal(['message1'], result.items.map(&:id))
    end

    test 'preview waits 1000 ms when there is no delay header' do
      result = get_preview(nil, [PENDING, READY])
      assert_equal([1000], @waits)
      assert_equal(2, @requests)
      assert_equal(IMAGE, result)
    end

    test 'preview waits a sub-second delay as given' do
      result = get_preview('500', [PENDING, READY])
      assert_equal([500], @waits)
      assert_equal(2, @requests)
      assert_equal(IMAGE, result)
    end

    test 'preview waits a delay over one second as given' do
      result = get_preview('1500', [PENDING, READY])
      assert_equal([1500], @waits)
      assert_equal(2, @requests)
      assert_equal(IMAGE, result)
    end

    test 'preview uses each listed delay in turn, then repeats the last' do
      result = get_preview('1000,2000,3000', [PENDING, PENDING, PENDING, PENDING, READY])
      assert_equal([1000, 2000, 3000, 3000], @waits)
      assert_equal(5, @requests)
      assert_equal(IMAGE, result)
    end

    test 'preview treats a delay that is not a number as 1000 ms' do
      result = get_preview('abc,,+500,-500,1500', [PENDING, PENDING, PENDING, PENDING, PENDING, READY])
      assert_equal([1000, 1000, 1000, 1000, 1500], @waits)
      assert_equal(6, @requests)
      assert_equal(IMAGE, result)
    end

    test 'preview throws a timeout error when the preview is not ready in time' do
      type = error_type { get_preview('60000', [PENDING]) }
      assert_equal([60_000, 60_000], @waits)
      assert_equal(3, @requests)
      assert_equal('preview_timeout', type)
    end

    test 'preview measures elapsed time in milliseconds' do
      type = error_type { get_preview('60700,59500', [PENDING]) }
      assert_equal([60_700], @waits)
      assert_equal(2, @requests)
      assert_equal('preview_timeout', type)
    end

    test 'preview reads the delay from the latest response' do
      result = get_preview(nil, [PENDING + ['500'], PENDING + ['1500'], READY])
      assert_equal([500, 1500], @waits)
      assert_equal(3, @requests)
      assert_equal(IMAGE, result)
    end
  end
end
