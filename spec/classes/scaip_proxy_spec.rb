require 'spec_helper'

describe 'scaip_proxy' do
  on_supported_os.each do |os, os_facts|
    context "on #{os}" do
      let(:facts) { os_facts }

      context 'without upstream_host' do
        it { is_expected.to compile.and_raise_error(/upstream_host is required/) }
      end

      context 'with default parameters' do
        let(:params) { { upstream_host: 'sip.example.com' } }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.to contain_class('scaip_proxy') }
        it { is_expected.to contain_class('scaip_proxy::params') }

        # Default: manage_repo=true, so apt::source should be present
        it { is_expected.to contain_apt__source('kamailio') }

        # Base + TLS packages (tls_enabled=true by default)
        it { is_expected.to contain_package('kamailio').with_ensure('installed') }
        it { is_expected.to contain_package('kamailio-tls-modules').with_ensure('installed') }
        # xhttp_prom is in the base kamailio package; no extra package needed for metrics
        it { is_expected.not_to contain_package('kamailio-extra-modules') }
        it do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(/xhttp_prom/)
            .with_content(/prom_dispatch/)
        end

        # Config files
        it { is_expected.to contain_file('/etc/kamailio/kamailio.cfg').with_ensure('file') }
        it { is_expected.to contain_file('/etc/kamailio/tls.cfg').with_ensure('file') }
        it { is_expected.to contain_file('/etc/default/kamailio').with_ensure('file') }
        it { is_expected.to contain_file('/etc/kamailio/tls').with_ensure('directory') }

        # A tls.reload builds the new TLS contexts, CA list included, while
        # the old ones are still held; 64 MB ran dry with the system CA bundle.
        it { is_expected.to contain_file('/etc/default/kamailio').with_content(%r{^SHM_MEMORY=128$}) }

        # Service
        it { is_expected.to contain_service('kamailio').with_ensure('running') }
        it { is_expected.to contain_service('kamailio').with_enable(true) }

        # Config changes should notify the service
        it { is_expected.to contain_file('/etc/kamailio/kamailio.cfg').that_notifies('Service[kamailio]') }
        # tls.cfg is reloaded through ctl.so instead: a restart drops every
        # device connection, tls.reload only affects new ones.
        it { is_expected.to contain_file('/etc/kamailio/tls.cfg').that_notifies('Exec[scaip_proxy tls.reload]') }
        it { is_expected.not_to contain_file('/etc/kamailio/tls.cfg').that_notifies('Service[kamailio]') }
        it { is_expected.to contain_file('/etc/default/kamailio').that_notifies('Service[kamailio]') }

        # A puppet agent under a C/POSIX locale reads the diff of a non-ASCII
        # file as invalid US-ASCII and shows "Binary files ... differ"
        # instead of the diff.
        ['/etc/kamailio/kamailio.cfg', '/etc/kamailio/tls.cfg', '/etc/default/kamailio'].each do |path|
          it "renders #{path} as pure ASCII" do
            content = catalogue.resource('file', path)[:content]
            expect(content.b).not_to match(%r{[^\x00-\x7F]}n)
          end
        end
      end

      # Each kamailio process keeps its own copy of every domain's CA list in
      # shm.  The server domain verifies no client certificate, so a CA list
      # there is memory spent on nothing.
      context 'with tls_ca_file' do
        let(:params) { { upstream_host: 'sip.example.com', tls_ca_file: '/etc/kamailio/tls/ca.pem' } }

        def tls_section(name)
          content = catalogue.resource('file', '/etc/kamailio/tls.cfg')[:content]
          content.split(%r{^(?=\[)}).find { |s| s.start_with?("[#{name}]") }
        end

        it 'verifies the upstream against it' do
          expect(tls_section('client:default')).to match(%r{^ca_list = /etc/kamailio/tls/ca\.pem$})
        end

        it 'loads no CA list for the server domain' do
          expect(tls_section('server:default')).not_to match(%r{^ca_list})
        end
      end

      context 'with manage_repo => false' do
        let(:params) { { upstream_host: 'sip.example.com', manage_repo: false } }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.not_to contain_apt__source('kamailio') }
        it { is_expected.to contain_package('kamailio') }
      end

      context 'with tls_enabled => false' do
        let(:params) { { upstream_host: 'sip.example.com', tls_enabled: false } }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.to contain_package('kamailio') }
        it { is_expected.not_to contain_package('kamailio-tls-modules') }
        it do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .without_content(/enable_tls/)
        end
      end

      # Without xhttp_prom_stats (or prom_counter/prom_gauge definitions)
      # /metrics answers "NO User defined metrics" - empty.
      context 'metrics_stats' do
        context 'by default' do
          let(:params) { { upstream_host: 'sip.example.com' } }

          it 'exports all internal statistics' do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^modparam\("xhttp_prom", "xhttp_prom_stats", "all"\)$})
          end
        end

        context 'narrowed' do
          let(:params) { { upstream_host: 'sip.example.com', metrics_stats: 'tm:' } }

          it do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^modparam\("xhttp_prom", "xhttp_prom_stats", "tm:"\)$})
          end
        end

        context 'empty' do
          let(:params) { { upstream_host: 'sip.example.com', metrics_stats: '' } }

          it do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .without_content(%r{xhttp_prom_stats})
          end
        end

        # It goes inside a quoted modparam; a quote or a newline would break
        # kamailio.cfg, and the restart that follows leaves kamailio dead.
        context 'with a quote in it' do
          let(:params) { { upstream_host: 'sip.example.com', metrics_stats: 'all")' } }

          it { is_expected.to compile.and_raise_error(%r{metrics_stats}) }
        end
      end

      context 'with metrics_enabled => false' do
        let(:params) { { upstream_host: 'sip.example.com', metrics_enabled: false } }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.not_to contain_package('kamailio-extra-modules') }
        it do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .without_content(/xhttp_prom/)
        end
      end

      # HTTP GET requests carry no Content-Length, which kamailio's TCP
      # reader otherwise rejects - it closes the connection without a reply,
      # so /health, /ready and /metrics all look dead to any ordinary HTTP
      # client.  http_reply_parse is not needed for them (tested 2026-10-07:
      # all three answer and nothing is logged without it), and it would make
      # the SIP listeners accept HTTP status lines too.
      context 'xhttp core parameters' do
        let(:params) { { upstream_host: 'sip.example.com' } }

        it 'accepts TCP messages without a Content-Length header' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{^tcp_accept_no_cl=yes$})
        end

        it 'does not set http_reply_parse' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .without_content(%r{^\s*http_reply_(parse|hack)\s*=})
        end
      end

      # The upstream holds idle TLS connections open for minutes.
      # TCP_USER_TIMEOUT only covers unacknowledged data, so a path that
      # dies while idle is found by the next alarm, 10 s late.  Keepalive
      # probes find it first.
      context 'tcp keepalive' do
        let(:params) { { upstream_host: 'sip.example.com' } }

        # kamailio's own default is tcp_keepalive=yes; what the module adds
        # is timers short enough to matter (the kernel waits 7200 s).
        it 'is on, with short timers, by default' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{^tcp_keepalive=yes$})
            .with_content(%r{^tcp_keepidle=60$})
            .with_content(%r{^tcp_keepintvl=10$})
            .with_content(%r{^tcp_keepcnt=3$})
        end

        context 'tuned' do
          let(:params) { { upstream_host: 'sip.example.com', tcp_keepidle: 120, tcp_keepintvl: 5, tcp_keepcnt: 4 } }

          it do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^tcp_keepidle=120$})
              .with_content(%r{^tcp_keepintvl=5$})
              .with_content(%r{^tcp_keepcnt=4$})
          end
        end

        context 'off' do
          let(:params) { { upstream_host: 'sip.example.com', tcp_keepalive: false } }

          it do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^tcp_keepalive=no$})
              .without_content(%r{^tcp_keepidle=})
          end
        end
      end

      # /health, /ready and /metrics are plain http and unauthenticated;
      # they need not sit on a routed address.
      context 'http_listen_address' do
        context 'by default' do
          let(:params) { { upstream_host: 'sip.example.com', listen_address: '192.0.2.10' } }

          it 'follows listen_address' do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^listen=tcp:192\.0\.2\.10:8080$})
          end
        end

        context 'set' do
          let(:params) { { upstream_host: 'sip.example.com', listen_address: '192.0.2.10', http_listen_address: '127.0.0.1' } }

          it do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^listen=tcp:127\.0\.0\.1:8080$})
              .without_content(%r{^listen=tcp:192\.0\.2\.10:8080$})
          end
        end
      end

      # The upstream sends its status MESSAGE back over our own upstream
      # connection, with an R-URI naming our socket - so uri==myself is
      # true and the old test relayed it straight back upstream.  With the
      # upstream's addresses known, requests from them are answered and
      # logged, and never relayed.
      # Both are matched and rendered as IPv4 only: $si is compared as a
      # string, and listen= takes no brackets.
      context 'IPv6 addresses' do
        context 'in upstream_addresses' do
          let(:params) { { upstream_host: 'sip.example.com', upstream_addresses: ['2001:db8::1'] } }

          it { is_expected.to compile.and_raise_error(/upstream_addresses/) }
        end

        context 'in http_listen_address' do
          let(:params) { { upstream_host: 'sip.example.com', http_listen_address: '::1' } }

          it { is_expected.to compile.and_raise_error(/http_listen_address/) }
        end
      end

      context 'upstream_addresses' do
        context 'unset' do
          let(:params) { { upstream_host: 'sip.example.com' } }

          it do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .without_content(%r{route\(FROM_UPSTREAM\)})
          end
        end

        context 'set' do
          let(:params) { { upstream_host: 'sip.example.com', upstream_addresses: ['203.0.113.1', '203.0.113.2'] } }

          # Only requests the upstream addresses to the proxy itself (the
          # status names our socket).  One it addresses to a device alias
          # must still reach the device branch.
          it 'absorbs only upstream requests addressed to the proxy, before the device branch' do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^    if \(\(\$si == "203\.0\.113\.1" \|\| \$si == "203\.0\.113\.2"\) && uri==myself\) \{\n        route\(FROM_UPSTREAM\);\n    \}\n(?:.*\n)*?    if \(uri==myself\) \{$})
          end

          it 'answers and logs, relaying nothing' do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{route\[FROM_UPSTREAM\] \{\s*(?:route\(BODYFIELDS\);\s*)?xlog\("L_INFO", "Status from \$si[^\n]*\$ci[^\n]*\);\s*sl_send_reply\("200", "OK"\);\s*exit;\s*\}}m)
          end
        end
      end

      # ctl.so gives kamcmd a control socket.  kamailio cannot reload its
      # routing script, but tls.reload re-reads tls.cfg and the certificate
      # files it names, for new connections, without dropping existing ones.
      context 'ctl' do
        context 'by default' do
          let(:params) { { upstream_host: 'sip.example.com' } }

          it 'loads ctl.so' do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^loadmodule "ctl\.so"$})
          end

          it 'reloads TLS on refresh only, after the service' do
            is_expected.to contain_exec('scaip_proxy tls.reload')
              .with_command('kamcmd tls.reload')
              .with_refreshonly(true)
              .that_requires('Service[kamailio]')
          end

          # A stopped kamailio, or one started before ctl.so was loaded, has
          # no control socket; there is nothing to reload, and a failed
          # kamcmd would fail the run.
          it 'skips the reload when kamailio does not answer' do
            is_expected.to contain_exec('scaip_proxy tls.reload')
              .with_onlyif('kamcmd core.version')
          end
        end

        context 'disabled' do
          let(:params) { { upstream_host: 'sip.example.com', ctl_enabled: false } }

          it { is_expected.to compile.with_all_deps }
          it { is_expected.to contain_file('/etc/kamailio/kamailio.cfg').without_content(%r{ctl\.so}) }
          it { is_expected.not_to contain_exec('scaip_proxy tls.reload') }
          it { is_expected.to contain_file('/etc/kamailio/tls.cfg').that_notifies('Service[kamailio]') }
        end

        context 'without TLS' do
          let(:params) { { upstream_host: 'sip.example.com', tls_enabled: false } }

          it { is_expected.to compile.with_all_deps }
          it { is_expected.not_to contain_exec('scaip_proxy tls.reload') }
        end
      end

      context 'with manage_service => false' do
        let(:params) { { upstream_host: 'sip.example.com', manage_service: false } }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.not_to contain_service('kamailio') }
        it { is_expected.not_to contain_exec('scaip_proxy tls.reload') }
      end

      context 'with manage_config => false' do
        let(:params) { { upstream_host: 'sip.example.com', manage_config: false } }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.not_to contain_file('/etc/kamailio/kamailio.cfg') }
      end

      context 'with extra_packages' do
        let(:params) { { upstream_host: 'sip.example.com', extra_packages: ['kamailio-utils-modules'] } }

        it { is_expected.to compile.with_all_deps }
        it { is_expected.to contain_package('kamailio-utils-modules') }
      end

      context 'with custom upstream' do
        let(:params) do
          {
            upstream_host:   'sip.example.com',
            upstream_port:   5061,
            upstream_scheme: 'sips',
            public_ip:       '203.0.113.1',
          }
        end

        it { is_expected.to compile.with_all_deps }
        it do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{sip\.example\.com})
        end
        it do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{alias=203\.0\.113\.1})
        end
      end

      # The upstream addresses its status to the source of our outbound
      # connection, the node IP, not public_ip.
      context 'with public_ip other than the node IP' do
        let(:facts) { os_facts.merge(networking: os_facts[:networking].merge(ip: '198.51.100.7')) }
        let(:params) do
          { upstream_host: 'sip.example.com', public_ip: '203.0.113.1', upstream_addresses: ['192.0.2.9'] }
        end

        it 'emits the node IP as an alias too, so the status is absorbed' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{^alias=203\.0\.113\.1$})
            .with_content(%r{^alias=198\.51\.100\.7$})
            .with_content(%r{^    if \(\(\$si == "192\.0\.2\.9"\) && uri==myself\) \{\n        route\(FROM_UPSTREAM\);})
        end
      end

      context 'without a node IP fact' do
        let(:facts) { os_facts.merge(networking: os_facts[:networking].reject { |k, _| k.to_s == 'ip' }) }
        let(:params) { { upstream_host: 'sip.example.com', public_ip: '203.0.113.1' } }

        it 'emits no empty alias' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{^alias=203\.0\.113\.1$})
            .without_content(%r{^alias=$})
        end
      end

      context 'with sip_domain' do
        let(:params) { { upstream_host: 'sip.example.com', sip_domain: 'proxy.example.com' } }

        it 'emits the sip_domain as a kamailio alias' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{^alias=proxy\.example\.com$})
        end
      end

      context 'without sip_domain or an fqdn fact' do
        let(:facts) { os_facts.merge(networking: os_facts[:networking].reject { |k, _| k.to_s == 'fqdn' }) }
        let(:params) { { upstream_host: 'sip.example.com' } }

        it 'emits no empty alias' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .without_content(%r{^alias=$})
        end
      end

      context 'with additional_aliases' do
        let(:params) do
          { upstream_host: 'sip.example.com', sip_domain: 'proxy.example.com',
            additional_aliases: ['test.example.com', 'old.example.com'] }
        end

        it 'emits each name as a kamailio alias next to sip_domain' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{^alias=proxy\.example\.com$})
            .with_content(%r{^alias=test\.example\.com$})
            .with_content(%r{^alias=old\.example\.com$})
        end
      end

      context 'without additional_aliases' do
        let(:params) { { upstream_host: 'sip.example.com', sip_domain: 'proxy.example.com' } }

        it 'emits only sip_domain and the public ip' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{\A(?:(?!^alias=).)*^alias=[^\n]*\n(?:(?!^alias=).)*^alias=proxy\.example\.com\n(?:(?!^alias=).)*\z}m)
        end
      end

      context 'log of the alarm fields' do
        let(:params) { { upstream_host: 'sip.example.com' } }

        it 'adds type, status code and ref to the routing line' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{route\[BODYFIELDS\]})
            .with_content(%r{Routing \$rm from \$si to \$du .*\$var\(fields\)})
        end

        # The body holds the subscriber's number (cid), and re.subst returns
        # its whole input when the pattern does not match.  So each pattern
        # matches every one-line string - the field is an optional group -
        # and yields the value or nothing.  The field is logged only when it
        # has the value's shape, so a pattern that fails to match after all
        # (an odd byte, a regex error) cannot log the body.  There is no =~
        # guard before the extraction: it is case-insensitive while
        # re.subst is not, which let <MTY> through to log the whole body.
        # These pin that shape; it was checked against real SIP messages
        # (one-line, CRLF, tabs, upper case, NUL, Latin-1) in kamailio 6.1.3.
        { 'mty' => ['[A-Za-z]+', '[a-z]+'], 'stc' => ['[0-9]+', '[0-9]+'], 'ref' => ['[0-9]+', '[0-9]+'] }.each do |field, (cls, shape)|
          it "takes #{field} with a pattern that matches any line" do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .with_content(%r{^    \$var\(field\) = \$\(var\(body\)\{re\.subst,/\^\(\.\*<#{field}>\(#{Regexp.escape(cls)}\)<\\/#{field}>\)\?\.\*\$/\\2/i\}\);\n    if \(\$var\(field\) =~ "\^#{Regexp.escape(shape)}\$"\) \{\n        \$var\(fields\) = \$var\(fields\) \+ " #{field}=" \+ \$var\(field\);\n    \}$})
          end
        end

        it 'runs no other re.subst on the body, and no =~ guard' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .without_content(%r{\$\(var\(body\)\{re\.subst,/(?!\^\(\.\*<(?:mty|stc|ref)>)})
            .without_content(%r{(?:\$rb|\$var\(body\)) =~})
        end

        # Each log call is read up to its closing parenthesis, strings and
        # nested parentheses included, so a call split over several lines
        # (kamailio joins adjacent string literals) is checked whole.  A
        # character scan rather than one regex over the file: a regex that
        # spans lines backtracks badly on older Ruby.  The device branch's
        # multi-line xlog is rendered only with upstream_addresses.
        [{}, { upstream_addresses: ['203.0.113.1'] }].each do |extra|
          context "with #{extra.empty? ? 'no other parameters' : extra.keys.join(', ')}" do
            let(:params) { { upstream_host: 'sip.example.com' }.merge(extra) }

            it 'never puts the body itself in a log line' do
              # every function of the xlog module (6.0), and the core's log()
              log_call = %r{\b(?:xlog[lm]?|xinfo|xnotice|xwarn|xerr|xdbgl?|xalert|xcrit|xbug|log)\s*\(}
              body_ref = %r{\$\(?(?:rb|mbu?)\b|\$\(?msg\(|\$\(?var\(body\)}
              content = catalogue.resource('File', '/etc/kamailio/kamailio.cfg')[:content]
              calls = []
              pos = 0
              while (m = log_call.match(content, pos))
                i = m.end(0)
                depth = 1
                quote = nil
                while i < content.length && depth.positive?
                  c = content[i]
                  if quote
                    i += 1 if c == '\\'
                    quote = nil if c == quote
                  elsif ['"', "'"].include?(c)
                    quote = c
                  elsif c == '('
                    depth += 1
                  elsif c == ')'
                    depth -= 1
                  end
                  i += 1
                end
                calls << content[m.begin(0)...i]
                pos = m.end(0)
              end
              expect(calls).not_to be_empty
              expect(calls.grep(body_ref)).to be_empty
              if extra.key?(:upstream_addresses)
                expect(calls.grep(%r{no connection alias.*cannot reach device}m)).not_to be_empty
              end
            end
          end
        end

        # A module can copy the body without any log call: siptrace sends whole
        # messages to a database or over the network, sipdump writes them to
        # files in /tmp and msilo stores MESSAGE bodies in a database.  So
        # only modules checked for that (kamailio 6.0 source) may be loaded.
        # Before adding one here, check that it keeps the body to itself.
        it 'loads only modules that do not store or send the body elsewhere' do
          checked = %w[tm sl rr pv maxfwd textops siputils xlog sanity nathelper tls xhttp ctl xhttp_prom]
          # The template too: a branch of it may not be rendered here.
          template = File.read(File.expand_path('../../templates/kamailio.cfg.erb', __dir__))
          rendered = catalogue.resource('File', '/etc/kamailio/kamailio.cfg')[:content]
          [template, rendered].each do |content|
            # Nothing but a whole plain line may load a module: kamailio also
            # takes several on a line, the name on the next one, and comments
            # in between.  So the word is not allowed in comments either.
            lines = content.lines(chomp: true).grep(%r{loadmodule}i)
            expect(lines).not_to be_empty
            expect(lines - checked.map { |m| %(loadmodule "#{m}.so") }).to be_empty
            # these could load a module, or change a name, unseen
            expect(content).not_to match(%r{(?:include|import)_file}i)
            expect(content).not_to match(%r{(?:#!|!!)(?!KAMAILIO$)\w})
          end
        end

        # kamailio's regexes do not cross a newline: on a multi-line body
        # re.subst replaces only the line it matched and keeps the rest of
        # the body - cid included - around the field.  So the fields are
        # taken from a copy with every run of control characters (CR, LF,
        # tab) collapsed to a space, and never from $rb itself.  A bodyless
        # request returns early: a transformation of an empty value logs an
        # error.
        it 'extracts the fields from a one-line copy of the body' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{route\[BODYFIELDS\] \{\n    \$var\(fields\) = "";\n    if \(!has_body\(\)\) \{\n        return;\n    \}\n    \$var\(body\) = \$\(rb\{re\.subst,/\[\[:cntrl:\]\]\+/ /g\}\);\n})
            .without_content(%r{\$\(rb\{re\.subst,[^\n]*<(?:mty|stc|ref)>})
        end

        context 'with log_alarm_fields false' do
          let(:params) { { upstream_host: 'sip.example.com', log_alarm_fields: false } }

          it 'leaves the routing line as it was' do
            is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
              .without_content(%r{BODYFIELDS})
              .with_content(%r{Routing \$rm from \$si to \$du \(R-URI: \$ru\) - Call-ID: \$ci\\n})
          end
        end
      end

      context 'directional routing' do
        let(:params) { { upstream_host: 'sip.example.com' } }

        it 'routes to UPSTREAM only when uri==myself' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{uri==myself\b.*route\(UPSTREAM\)}m)
        end

        it 'adds a contact alias for devices that omit the Contact header' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{add_contact_alias})
        end

        # Without upstream_addresses nobody may use the device branch: an
        # R-URI ;alias= names any address, so it would be an open relay.
        it 'refuses requests not addressed to the proxy' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .without_content(%r{handle_ruri_alias})
            .with_content(%r{^        route\(UPSTREAM\);\n    \}\n(?:(?!route\(RELAY\)).)*sl_send_reply\("403", "Forbidden"\);\n    exit;\n\}}m)
        end

        context 'with upstream_addresses' do
          let(:params) { { upstream_host: 'sip.example.com', upstream_addresses: ['203.0.113.1', '203.0.113.2'] } }

          # Substring positions rather than one regex over the request
          # route: such a regex backtracks exponentially on Ruby < 3.3,
          # which does not memoize, and hung the CI for six hours.
          it 'reaches a device alias only for requests from the upstream, and refuses the rest' do
            content = catalogue.resource('file', '/etc/kamailio/kamailio.cfg')[:content]
            start = content.index(%(\n    if ($si == "203.0.113.1" || $si == "203.0.113.2") {\n))
            expect(start).not_to be_nil
            route_end = content.index("\n}\n", start)
            expect(route_end).not_to be_nil
            branch = content[start..route_end + 2]
            alias_at = branch.index("\n        if (!handle_ruri_alias()) {\n")
            relay = "\n        route(RELAY);\n    }\n"
            relay_at = branch.index(relay)
            expect(alias_at).not_to be_nil
            expect(relay_at).not_to be_nil
            expect(alias_at).to be < relay_at
            expect(branch.index('route(RELAY)', relay_at + relay.length)).to be_nil
            expect(branch).to end_with(%(\n    sl_send_reply("403", "Forbidden");\n    exit;\n}\n))
          end
        end
      end

      context 'Request-URI and To header rewriting' do
        let(:params) { { upstream_host: 'sip.example.com' } }

        # The upstream rejects requests with the proxy hostname in the Request-URI
        # and To header; both must be rewritten to upstream_host before forwarding.
        it 'rewrites the Request-URI domain to the upstream host' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{\$rd\s*=\s*"sip\.example\.com"})
        end

        it 'removes the original To header' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{remove_hf\("To"\)})
        end

        it 'appends a rewritten To header with the upstream host' do
          is_expected.to contain_file('/etc/kamailio/kamailio.cfg')
            .with_content(%r{append_hf\("To:.*sip\.example\.com})
        end
      end
    end
  end

  # The catalogue checks above see only the template branches their
  # parameters render; the sources themselves must be ASCII throughout.
  Dir[File.expand_path('../../templates/*', __dir__)].each do |template|
    it "keeps #{File.basename(template)} pure ASCII" do
      expect(File.binread(template)).not_to match(%r{[^\x00-\x7F]}n)
    end
  end
end
