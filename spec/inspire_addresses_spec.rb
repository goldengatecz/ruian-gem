require 'ruian'

RSpec.describe Ruian::InspireAddresses do
  let(:http) { instance_double(Ruian::CuzkHttp) }
  let(:client) { described_class.new(http: http) }

  def reply(xml)
    allow(http).to receive(:get).and_yield(xml).and_return(true)
  end

  it 'accepts an absent code only when requested and the result is complete' do
    reply('<wfs:FeatureCollection xmlns:wfs="http://www.opengis.net/wfs/2.0" numberMatched="0" numberReturned="0"/>')
    expect { client.each_address([27874109]) {} }.to raise_error(described_class::Error, /missing 27874109/)
    expect { |block| client.each_address([27874109], allow_missing: true, &block) }.not_to yield_control
  end

  it 'rejects truncated or failed WFS queries even when missing codes are allowed' do
    ['<wfs:FeatureCollection xmlns:wfs="http://www.opengis.net/wfs/2.0" numberMatched="1" numberReturned="0"/>',
     '<ExceptionReport/>'].each do |xml|
      reply(xml)
      expect { client.each_address([27874109], allow_missing: true) {} }.to raise_error(described_class::Error)
    end
  end
end
