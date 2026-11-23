require 'ruian'

RSpec.describe Ruian::VfrChanges do
  let(:source) { described_class.new(http: http) }
  let(:http) { instance_double(Ruian::CuzkHttp) }
  let(:base_date) { Date.new(2026, 11, 16) }
  let(:series) { described_class::STANDARD }
  let(:header) { described_class::NAMESPACES.fetch(series) }

  def stub_release(day, previous)
    name = "202611#{day}_#{series}.xml"
    xml = <<~XML
      <vf:VymennyFormat xmlns:vf="#{header}">
        <vf:Hlavicka>
          <vf:TypDavky>Prirustek</vf:TypDavky><vf:TypSouboru>#{series}</vf:TypSouboru>
          <vf:Datum>2026-11-#{day + 1}T00:00:00</vf:Datum>
          <vf:PredchoziSoubor>202611#{previous}_#{series}.xml.zip</vf:PredchoziSoubor>
        </vf:Hlavicka>
        <vf:Data>
          <vf:AdresniMista><vf:AdresniMisto>
            <vf:Kod>80</vf:Kod><vf:CisloDomovni>21</vf:CisloDomovni><vf:Psc>11000</vf:Psc>
          </vf:AdresniMisto></vf:AdresniMista>
          <vf:ZaniklePrvky><vf:ZaniklyPrvek>
            <vf:TypPrvkuKod>AD</vf:TypPrvkuKod><vf:PrvekId>81</vf:PrvekId>
          </vf:ZaniklyPrvek><vf:ZaniklyPrvek>
            <vf:TypPrvkuKod>CO</vf:TypPrvkuKod><vf:PrvekId>82</vf:PrvekId>
          </vf:ZaniklyPrvek></vf:ZaniklePrvky>
        </vf:Data>
      </vf:VymennyFormat>
    XML
    serve_zip(name, xml)
  end

  def serve_zip(name, xml)
    payload = Zip::OutputStream.write_buffer do |zip|
      zip.put_next_entry(name)
      zip.write(xml)
    end.string
    allow(http).to receive(:get).with(a_string_ending_with(name + '.zip'), missing_ok: true, max_bytes: anything)
      .and_yield(payload).and_return(true)
  end

  before do
    allow(http).to receive(:get).with(a_string_ending_with("20261117_#{series}.xml.zip"),
      missing_ok: true, max_bytes: anything).and_return(false)
  end

  it 'accepts a skipped calendar day when the provider links to the confirmed release' do
    stub_release(18, 16)
    records = []
    result = source.each_release(series, snapshot_on: base_date, previous: nil, through: base_date + 2) do |release|
      records.concat(release.records)
    end
    expect(result).to eq('20261118_ST_ZZSZ.xml.zip')
    expect(records.map { |record| [record.type, record.code] }).to eq([[:address, 80], [:removed_address, 81], [:removed_city_part, 82]])
    expect(records.first.attributes.fetch(:point)).to be_nil
  end

  it 'checks the byte budget before parsing any XML' do
    stub_release(18, 16)
    # Model a reader returning one byte past its budget using a small in-memory stream.
    entry = instance_double(Zip::Entry, name: '20261118_ST_ZZSZ.xml', file?: true, size: 3)
    input = double('chunk reader')
    expect(input).to receive(:sysread).twice.and_return('abc', 'd')
    allow(entry).to receive(:get_input_stream).and_yield(input)
    allow(Zip::File).to receive(:open).and_yield(instance_double(Zip::File, entries: [entry]))
    expect(source).not_to receive(:read_release)
    expect { source.fetch(series, base_date + 2) }.to raise_error(Ruian::ZipExtraction::LimitExceeded)
  end

  it 'checks the entry count before loading the directory' do
    stub_release(18, 16)
    allow(Zip::File).to receive(:count_entries).and_return(2)
    expect(Zip::File).not_to receive(:open)
    expect { source.fetch(series, base_date + 2) }.to raise_error(described_class::Error, /single ZIP entry/)
  end

  context 'with a formatted address release' do
    let(:series) { described_class::ADDRESSES }

    it 'returns the official house number type and optional address components without WFS' do
      name = '20261118_ST_ZADS.xml'
      serve_zip(name, <<~XML)
        <vf:VymennyFormatAdres xmlns:vf="#{header}">
          <vf:Hlavicka><vf:TypDavky>Prirustek</vf:TypDavky><vf:TypSouboru>ST_ZADS</vf:TypSouboru>
            <vf:Datum>2026-11-19T00:01:00</vf:Datum><vf:PredchoziSoubor>20261116_ST_ZADS.xml.zip</vf:PredchoziSoubor>
          </vf:Hlavicka>
          <vf:Data><vf:Adresy><vf:Adresa>
            <vf:TypZmeny>UPDATE</vf:TypZmeny><vf:AdresniMistoKod>40194540</vf:AdresniMistoKod>
            <vf:ObecKod>554804</vf:ObecKod><vf:TypCislaDomovnihoKod>2</vf:TypCislaDomovnihoKod>
            <vf:CisloDomovni>4324</vf:CisloDomovni><vf:MopNazev>Praha 1</vf:MopNazev>
          </vf:Adresa></vf:Adresy></vf:Data>
        </vf:VymennyFormatAdres>
      XML
      record = source.fetch(series, base_date + 2).records.fetch(0)
      expect(record.attributes).to include(house_type: 'č.ev.', house_number: 4324, mop_name: 'Praha 1')
    end
  end

  it 'skips confirmed calendar days but still checks the previous release name' do
    stub_release(18, 16)
    allow(source).to receive(:fetch).and_call_original
    expect(source).not_to receive(:fetch).with(series, base_date + 1)
    args = { snapshot_on: base_date, confirmed_on: base_date + 1, through: base_date + 2 }
    expect(source.each_release(series, **args, previous: '20261116_ST_ZZSZ.xml.zip') {}).to eq('20261118_ST_ZZSZ.xml.zip')
    stub_release(18, 17)
    expect { source.each_release(series, **args, previous: '20261116_ST_ZZSZ.xml.zip') {} }.to raise_error(described_class::Error, /Gap/)
  end

  it 'rejects a missing predecessor without yielding the newer release' do
    stub_release(18, 17)
    expect do
      source.each_release(series, snapshot_on: base_date, previous: nil, through: base_date + 2) do
        raise 'Published a release with a missing predecessor'
      end
    end.to raise_error(described_class::Error, /Gap in RUIAN/)
  end
end
