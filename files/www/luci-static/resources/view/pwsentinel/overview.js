'use strict';
'require view';
'require form';
'require fs';
'require ui';
'require uci';

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('passwall2').catch(function() { return null; }),
			uci.load('pwsentinel').catch(function() { return null; }),
			fs.read('/var/run/pwsentinel/latest_benchmark.json').catch(function() {
				return fs.read('/tmp/run/pwsentinel/latest_benchmark.json');
			}).catch(function() { return null; }),
			fs.read('/var/run/pwsentinel/health.json').catch(function() {
				return fs.read('/tmp/run/pwsentinel/health.json');
			}).catch(function() { return null; })
		]);
	},

	render: function(data) {
		var bench_raw = data[2];
		var bench_data = null;

		if (bench_raw) {
			try {
				bench_data = JSON.parse(bench_raw);
			} catch(e) {
				bench_data = null;
			}
		}

		var health_data = null;
		if (data[3]) {
			try {
				health_data = JSON.parse(data[3]);
			} catch(e) {
				health_data = null;
			}
		}

		// Escape anything that comes from UCI/JSON before it reaches rawhtml.
		// Node remarks originate from third-party subscriptions, so treat every
		// interpolated value as untrusted text, never as markup.
		function esc(v) {
			return String(v == null ? '' : v).replace(/[&<>"']/g, function(c) {
				return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
			});
		}

		function hnum(v) {
			var n = Number(v);
			return isFinite(n) ? n : 0;
		}

		// Active-path quality card (rate over a sliding window, not one probe).
		// Built by a function so the 30s poll below can re-render just this card
		// when a new cron sample lands, without reloading the whole form.
		function buildQualityHtml(hd) {
			if (!hd || !hd.verdict) {
				return '<div class="alert-message" style="margin-bottom:16px;">' +
					_('No quality sample yet. Click <strong>🩺 Health Check</strong> to measure the real success rate of the active tunnel.') +
					'</div>';
			}

			var hv = String(hd.verdict);
			var vcolor = (hv === 'HEALTHY') ? '#28a745' :
				((hv === 'DEGRADED') ? '#ffc107' : ((hv === 'LINK_DOWN') ? '#6c757d' : '#dc3545'));
			var hrate = Math.max(0, Math.min(100, hnum(hd.success_rate)));
			var th = hd.thresholds || {};
			var healthyPct = isFinite(Number(th.healthy)) ? Number(th.healthy) : 80;
			var degradePct = isFinite(Number(th.degraded)) ? Number(th.degraded) : 50;

			var spark = '';
			var hist = hd.history || [];
			for (var hi = 0; hi < hist.length; hi++) {
				var hr = Math.max(0, Math.min(100, hnum(hist[hi].rate)));
				var hc = (hr >= healthyPct) ? '#28a745' : ((hr >= degradePct) ? '#ffc107' : '#dc3545');
				spark += '<span title="' + esc(hist[hi].time) + ' — ' + hr + '%" style="display:inline-block;width:7px;height:' +
					Math.max(3, Math.round(hr / 2)) + 'px;background:' + hc +
					';margin-right:2px;border-radius:1px;vertical-align:bottom;"></span>';
			}

			var errs = hd.errors || {};
			var err_txt = [];
			for (var ek in errs) { err_txt.push(esc(ek) + ' ×' + esc(errs[ek])); }

			var link = hd.link || {};
			var hnode = hd.node || {};
			var curn = uci.get('passwall2', 'rulenode', 'default_node') || 'None';
			var stale = hnode.id && curn && hnode.id !== curn;
			var node_line = _('sampled on ') + esc(hnode.name || hnode.id || '?') +
				(stale ? ' — ⚠ ' + _('not the active node') + ' (' + esc(curn) + '), ' + _('re-run Health Check') : '');

			return '<div style="background:#fff; border:2px solid ' + vcolor + '; border-radius:8px; padding:14px 16px; margin-bottom:16px;">' +
					'<div style="display:flex; align-items:center; gap:18px; flex-wrap:wrap;">' +
						'<div style="font-size:2.0em; font-weight:bold; color:' + vcolor + '; line-height:1;">' +
							hrate + '<small style="font-size:0.4em;">%</small></div>' +
						'<div>' +
							'<div style="font-weight:bold; color:' + vcolor + '; font-size:0.95em;">' + esc(hv) + '</div>' +
							'<small style="color:#6c757d;">' + hnum(hd.success) + '/' + hnum(hd.probe_count) +
								' probes ok · streak ' + hnum(hd.consecutive_failures) + ' · ' + esc(hd.timestamp || '') + '</small><br>' +
							'<small style="color:' + (stale ? '#dc3545' : '#adb5bd') + ';">' + node_line + '</small>' +
						'</div>' +
						'<div style="margin-left:auto; text-align:right;">' +
							'<small style="color:#6c757d;">Link: WAN ' + (link.wan_up ? 'up' : 'down') +
								' · gateway ' + (link.gateway_ok ? 'ok' : 'unreachable') +
								' · inet ' + (link.inet_ok ? 'ok' : 'dead') + '</small><br>' +
							'<small style="color:#6c757d;">' + (err_txt.length ? err_txt.join(' · ') : 'no failures') + '</small>' +
						'</div>' +
					'</div>' +
					'<div style="margin-top:10px;">' + spark +
						' <small style="color:#adb5bd; margin-left:6px;">last ' + hist.length + ' samples</small></div>' +
				'</div>';
		}

		var quality_html = '<div id="pws-quality">' + buildQualityHtml(health_data) + '</div>';

		// Current State from PassWall 2 UCI
		var current_node_id = uci.get('passwall2', 'rulenode', 'default_node') || 'None';
		var current_node_name = 'Unknown';
		if (current_node_id !== 'None') {
			current_node_name = uci.get('passwall2', current_node_id, 'remarks') || current_node_id;
		}
		var current_doh = uci.get('passwall2', '@global[0]', 'remote_dns_doh') || 'None';

		// Sentinel Proposed State (from UCI or latest benchmark JSON fallback)
		// Prefer the latest benchmark report: after a run with no winner it
		// says so explicitly instead of resurrecting the previous UCI winner.
		var best_node_name, best_node_id;
		if (bench_data && bench_data.timestamp) {
			if (bench_data.best_node) {
				best_node_name = bench_data.best_node.remarks || 'Unknown';
				best_node_id = bench_data.best_node.id || 'None';
			} else {
				best_node_name = _('No healthy node passed the deep test');
				best_node_id = 'None';
			}
		} else {
			best_node_name = uci.get('pwsentinel', 'main', 'best_node_name') || 'Pending First Check';
			best_node_id = uci.get('pwsentinel', 'main', 'best_node_id') || 'None';
		}
		var best_doh = uci.get('pwsentinel', 'main', 'best_doh_url') ||
			(bench_data && bench_data.best_doh ? bench_data.best_doh.doh : 'None');
		var best_direct = uci.get('pwsentinel', 'main', 'best_direct_dns') ||
			(bench_data && bench_data.best_direct ? bench_data.best_direct.ip : 'None');
		var last_run = uci.get('pwsentinel', 'main', 'last_run_time') ||
			(bench_data && bench_data.timestamp ? bench_data.timestamp : 'Never');
		var auto_apply = (uci.get('pwsentinel', 'main', 'auto_apply') === '1');

		var m = new form.Map('pwsentinel', _('PassWall Sentinel'),
			_('Tests PassWall 2 nodes and DNS from the WAN interface, measures the active tunnel, and applies changes only with a backup and rollback.'));

		var s = m.section(form.NamedSection, 'main', 'settings');
		s.anonymous = true;

		// Tabs
		s.tab('dashboard', _('Dashboard & Live Results'));
		s.tab('general', _('General Settings'));
		s.tab('quality', _('Quality & Failover'));
		s.tab('failsafe', _('Failsafe & Anti-Brick'));

		// --- TAB 1: DASHBOARD ---
		var o = s.taboption('dashboard', form.DummyValue, '_status_dashboard');
		o.rawhtml = true;
		o.cfgvalue = function() {
			var badge_auto = auto_apply ?
				'<span class="badge" style="background:#28a745;color:#fff;padding:3px 8px;border-radius:4px;font-size:0.85em;">Automatic</span>' :
				'<span class="badge" style="background:#ffc107;color:#000;padding:3px 8px;border-radius:4px;font-size:0.85em;">Manual Approval</span>';

			return quality_html + '<div style="background:#f8f9fa; border:1px solid #e9ecef; border-radius:8px; padding:16px; margin-bottom:16px;">' +
				'<div style="display:grid; grid-template-columns: repeat(auto-fit, minmax(240px, 1fr)); gap:16px;">' +
					'<div>' +
						'<strong>Active PassWall 2 Node:</strong><br>' +
						'<span style="font-size:1.1em; color:#007bff; font-weight:bold;">' + esc(current_node_name) + '</span><br>' +
						'<small style="color:#6c757d;">ID: ' + esc(current_node_id) + '</small>' +
					'</div>' +
					'<div>' +
						'<strong>Active Remote DoH DNS:</strong><br>' +
						'<span style="font-size:1.0em; color:#17a2b8; font-weight:bold;">' + esc(current_doh) + '</span><br>' +
						'<small style="color:#6c757d;">Protection Mode: ' + badge_auto + '</small>' +
					'</div>' +
					'<div>' +
						'<strong>Latest Benchmark Winner:</strong><br>' +
						'<span style="font-size:1.1em; color:#28a745; font-weight:bold;">' + esc(best_node_name) + '</span><br>' +
						'<small style="color:#6c757d;">Proposed DoH: ' + esc(best_doh) + '</small>' +
					'</div>' +
					'<div>' +
						'<strong>Last Check Time:</strong><br>' +
						'<span style="font-size:1.0em; color:#495057;">' + esc(last_run) + '</span><br>' +
						'<small style="color:#6c757d;">Direct International DNS: ' + esc(best_direct) + '</small>' +
					'</div>' +
				'</div>' +
			'</div>';
		};

		// Action Buttons
		o = s.taboption('dashboard', form.DummyValue, '_actions');
		o.rawhtml = true;
		o.cfgvalue = function() {
			return '<div style="display:flex; gap:10px; margin-bottom:20px; flex-wrap:wrap;">' +
				'<button class="cbi-button cbi-button-apply" id="btn-run-bench" style="font-weight:bold;">⚡ Run Benchmark Now</button>' +
				'<button class="cbi-button cbi-button-action" id="btn-run-health" style="font-weight:bold;">🩺 Health Check</button>' +
				'<button class="cbi-button cbi-button-save" id="btn-apply-rec" style="font-weight:bold;">✅ Apply Recommendation</button>' +
				'<button class="cbi-button cbi-button-reset" id="btn-rollback" style="font-weight:bold;">⏪ Rollback Snapshot</button>' +
			'</div>';
		};

		// Detailed Benchmark Results Display (Tables)
		o = s.taboption('dashboard', form.DummyValue, '_bench_results');
		o.rawhtml = true;
		o.cfgvalue = function() {
			if (!bench_data) {
				return '<div class="alert-message warning">' +
					_('No benchmark results found yet. Click <strong>"Run Benchmark Now"</strong> to audit all nodes and 50 direct DNS servers.') +
					'</div>';
			}

			var html = '<div style="margin-top:20px;">';

			// --- TABLE 1: TOP 5 NODE BENCHMARK RANKINGS ---
			html += '<h3>🏆 Top Candidate Nodes Ranking</h3><p style="color:#6c757d;margin-bottom:8px;">Phase 1 (ping/jitter) runs directly on WAN; Phase 2 measures real TTFB through an ephemeral SOCKS5 listener per node. Rows marked FAIL/TCP_ONLY never passed a deep test, so their score is not comparable.</p>';
			html += '<div class="table" style="width:100%; overflow-x:auto;">' +
				'<table class="table cbi-section-table" style="width:100%;">' +
				'<tr class="tr cbi-section-table-titles">' +
					'<th class="th">Rank</th>' +
					'<th class="th">Node Remarks</th>' +
					'<th class="th">Protocol / Transport</th>' +
					'<th class="th">Direct TCP Ping</th>' +
					'<th class="th">Jitter</th>' +
					'<th class="th">TTFB (Real Bypass)</th>' +
					'<th class="th">Composite Score</th>' +
					'<th class="th">Status</th>' +
				'</tr>';

			var nodes = bench_data.nodes || [];
			if (nodes.length === 0) {
				html += '<tr class="tr"><td class="td" colspan="8">No active candidate nodes recorded.</td></tr>';
			} else {
				for (var i = 0; i < Math.min(5, nodes.length); i++) {
					var n = nodes[i];
					var is_best = (i === 0 && n.status === 'OK');
					var row_style = is_best ? 'background:rgba(40,167,69,0.12); font-weight:bold;' : '';
					var badge = is_best ? '<span class="badge" style="background:#28a745;color:#fff;padding:2px 8px;border-radius:4px;font-weight:bold;">🏆 Winner #1</span>' : '<span class="badge" style="background:#6c757d;color:#fff;padding:2px 6px;border-radius:4px;">#' + (i + 1) + '</span>';

					var status_badge = (n.status === 'OK') ? '<span style="color:#28a745;font-weight:bold;">✔ OK</span>' :
						((n.status === 'TCP_ONLY') ? '<span style="color:#17a2b8;font-weight:bold;">⚡ TCP Reachable</span>' :
						'<span style="color:#dc3545;font-weight:bold;">✖ ' + esc(n.status || 'FAIL') + '</span>');

					html += '<tr class="tr cbi-section-table-row" style="' + row_style + '">' +
						'<td class="td">' + badge + '</td>' +
						'<td class="td"><strong>' + esc(n.remarks || 'Unknown') + '</strong><br><small style="color:#888;">ID: ' + esc(n.id) + '</small></td>' +
						'<td class="td">' + esc(n.protocol || '-') + ' / ' + esc(n.transport || 'raw') + '</td>' +
						'<td class="td">' + (typeof(n.tcp_rtt) === 'number' ? n.tcp_rtt.toFixed(1) + ' ms' : 'N/A') + '</td>' +
						'<td class="td">' + (typeof(n.jitter) === 'number' ? n.jitter.toFixed(1) + ' ms' : '< 1 ms') + '</td>' +
						'<td class="td">' + (typeof(n.ttfb) === 'number' ? n.ttfb.toFixed(1) + ' ms' : esc(n.ttfb || 'N/A')) + '</td>' +
						'<td class="td">' + (typeof(n.score) === 'number' && n.status === 'OK' ? n.score.toFixed(1) : '—') + '</td>' +
						'<td class="td">' + status_badge + '</td>' +
					'</tr>';
				}
			}
			html += '</table></div><br><br>';

			// Process DNS Providers
			var dns_list = bench_data.dns || [];
			var foreign_dns = [];
			var domestic_dns = [];

			var best_doh_item = bench_data.best_doh || null;
			var best_tcp_item = bench_data.best_tcp || null;
			var best_udp_item = bench_data.best_udp || null;
			var best_domestic_item = bench_data.best_domestic || null;

			for (var k = 0; k < dns_list.length; k++) {
				var item = dns_list[k];
				if (item.type === 'domestic') {
					domestic_dns.push(item);
					if (item.udp_status === 'OK' && typeof(item.udp_time) === 'number') {
						if (!best_domestic_item || item.udp_time < (best_domestic_item.udp_time || 9999)) {
							best_domestic_item = item;
						}
					}
				} else {
					foreign_dns.push(item);
					if (item.doh_status === 'OK' && typeof(item.doh_time) === 'number') {
						if (!best_doh_item || item.doh_time < (best_doh_item.doh_time || 9999)) {
							best_doh_item = item;
						}
					}
					if (item.tcp_status === 'OK' && typeof(item.tcp_time) === 'number') {
						if (!best_tcp_item || item.tcp_time < (best_tcp_item.tcp_time || 9999)) {
							best_tcp_item = item;
						}
					}
					if (item.udp_status === 'OK' && typeof(item.udp_time) === 'number') {
						if (!best_udp_item || item.udp_time < (best_udp_item.udp_time || 9999)) {
							best_udp_item = item;
						}
					}
				}
			}

			function renderDnsRow(d) {
				var is_best_doh = (best_doh_item && best_doh_item.ip === d.ip);
				var is_best_tcp = (best_tcp_item && best_tcp_item.ip === d.ip);
				var is_best_udp = (best_udp_item && best_udp_item.ip === d.ip);
				var is_best_dom = (best_domestic_item && best_domestic_item.ip === d.ip);

				var d_style = '';
				var badges = [];

				if (is_best_doh) {
					d_style = 'background:rgba(23,162,184,0.12); font-weight:bold;';
					badges.push('<span class="badge" style="background:#17a2b8;color:#fff;padding:2px 6px;border-radius:4px;margin-right:4px;">🛡️ Best Remote DoH</span>');
				}
				if (is_best_tcp) {
					d_style = d_style || 'background:rgba(111,66,193,0.1); font-weight:bold;';
					badges.push('<span class="badge" style="background:#6f42c1;color:#fff;padding:2px 6px;border-radius:4px;margin-right:4px;">🚀 Best International TCP</span>');
				}
				if (is_best_udp) {
					d_style = d_style || 'background:rgba(40,167,69,0.1); font-weight:bold;';
					badges.push('<span class="badge" style="background:#28a745;color:#fff;padding:2px 6px;border-radius:4px;margin-right:4px;">⚡ Best International UDP</span>');
				}
				if (is_best_dom) {
					d_style = 'background:rgba(0,123,255,0.08); font-weight:bold;';
					badges.push('<span class="badge" style="background:#007bff;color:#fff;padding:2px 6px;border-radius:4px;margin-right:4px;">🇮🇷 Domestic (Reference Only)</span>');
				}

				if (d.udp_status === 'POISONED') {
					badges.push('<span class="badge" style="background:#dc3545;color:#fff;padding:2px 6px;border-radius:4px;">🚫 Censored / Poisoned</span>');
				} else if (badges.length === 0) {
					if (d.udp_status === 'OK' || d.tcp_status === 'OK' || d.doh_status === 'OK') {
						badges.push('<span style="color:#28a745;">Clean & Reachable</span>');
					} else {
						badges.push('<span style="color:#6c757d;">Unreachable</span>');
					}
				}

				var udp_str = '-';
				if (d.udp_status === 'POISONED') {
					udp_str = '<span style="color:#dc3545;font-weight:bold;">POISONED (Fake IP)</span>';
				} else if (d.udp_status === 'OK' && typeof(d.udp_time) === 'number') {
					udp_str = '<span style="color:#28a745;">' + d.udp_time.toFixed(1) + ' ms</span>';
				} else {
					udp_str = '<span style="color:#6c757d;">' + esc(d.udp_status || 'TIMEOUT') + '</span>';
				}

				var tcp_str = d.tcp_status === 'OK' && typeof(d.tcp_time) === 'number' ? d.tcp_time.toFixed(1) + ' ms' : '<span style="color:#6c757d;">' + esc(d.tcp_status || 'FAIL') + '</span>';
				var doh_str = d.doh_status === 'OK' && typeof(d.doh_time) === 'number' ? '<span style="color:#17a2b8;">' + d.doh_time.toFixed(1) + ' ms</span>' : '<span style="color:#6c757d;">' + esc(d.doh_status || 'N/A') + '</span>';

				return '<tr class="tr cbi-section-table-row" style="' + d_style + '">' +
					'<td class="td"><strong>' + esc(d.name) + '</strong></td>' +
					'<td class="td"><code>' + esc(d.ip) + '</code></td>' +
					'<td class="td">' + udp_str + '</td>' +
					'<td class="td">' + tcp_str + '</td>' +
					'<td class="td">' + doh_str + '</td>' +
					'<td class="td">' + badges.join(' ') + '</td>' +
				'</tr>';
			}

			// --- TABLE 2: FOREIGN & INTERNATIONAL DNS (DIRECT WAN) ---
			html += '<h3>🛡️ Foreign & International DNS Providers (Direct WAN Audit)</h3>';
			html += '<p style="color:#6c757d;margin-bottom:8px;">Evaluates direct UDP 53 poisoning, TCP 53 fallback, and secure DoH 443 resolution against censorship firewalls. Only clean, unpoisoned international DNS are eligible as primary system or direct resolvers.</p>';
			html += '<div class="table" style="width:100%; max-height:420px; overflow-y:auto; overflow-x:auto;">' +
				'<table class="table cbi-section-table" style="width:100%;">' +
				'<tr class="tr cbi-section-table-titles" style="position:sticky; top:0; background:#f0f0f0; z-index:2;">' +
					'<th class="th">Provider Name</th>' +
					'<th class="th">IP Address</th>' +
					'<th class="th">UDP 53 (Direct)</th>' +
					'<th class="th">TCP 53 (Direct)</th>' +
					'<th class="th">DoH 443 (Direct)</th>' +
					'<th class="th">Assessment & Best Category</th>' +
				'</tr>';

			for (var j = 0; j < foreign_dns.length; j++) {
				html += renderDnsRow(foreign_dns[j]);
			}
			html += '</table></div><br><br>';

			// --- TABLE 3: IRANIAN DOMESTIC & ANTI-SANCTION RESOLVERS ---
			html += '<h3>🇮🇷 Domestic Iranian Resolvers (سامانه‌های تحریم‌شکن - صرفاً جهت اطلاع)</h3>';
			html += '<p style="color:#6c757d;margin-bottom:8px;">Domestic anti-sanction services (Shecan, Electro, Radar Game, 403.online, Begzar) are tested for informational reference only. As per router security policy, domestic resolvers are strictly prohibited from being applied as primary or direct DNS to prevent DNS tampering, ISP surveillance, and certificate breakage.</p>';
			html += '<div class="table" style="width:100%; overflow-x:auto;">' +
				'<table class="table cbi-section-table" style="width:100%;">' +
				'<tr class="tr cbi-section-table-titles" style="background:#e8f4f8;">' +
					'<th class="th">Domestic Resolver</th>' +
					'<th class="th">IP Address</th>' +
					'<th class="th">UDP 53 (Direct)</th>' +
					'<th class="th">TCP 53 (Direct)</th>' +
					'<th class="th">DoH 443 (Direct)</th>' +
					'<th class="th">Assessment & Best Category</th>' +
				'</tr>';

			for (var m_idx = 0; m_idx < domestic_dns.length; m_idx++) {
				html += renderDnsRow(domestic_dns[m_idx]);
			}
			html += '</table></div></div>';

			return html;
		};

		// --- TAB 2: GENERAL SETTINGS ---
		o = s.taboption('general', form.Flag, 'enabled', _('Enable Sentinel'), _('Enable the background scheduling and watchdog daemon'));
		o.default = '0';
		o.rmempty = false;

		o = s.taboption('general', form.Flag, 'auto_apply', _('Auto-Apply Winners'), _('Automatically update PassWall 2 default_node and DNS without manual approval'));
		o.default = '0';
		o.rmempty = false;

		o = s.taboption('general', form.Flag, 'use_domestic_as_primary', _('Allow Domestic DNS as Primary'), _('DANGEROUS: Permitting Iranian domestic DNS as primary exposes network to DNS hijacking and instability. Keep DISABLED for security.'));
		o.default = '0';
		o.rmempty = false;

		o = s.taboption('general', form.ListValue, 'check_interval', _('Benchmark Interval'), _('How often Sentinel should automatically run the isolated benchmark'));
		o.value('1h', _('Every 1 Hour'));
		o.value('2h', _('Every 2 Hours'));
		o.value('6h', _('Every 6 Hours (Recommended)'));
		o.value('12h', _('Every 12 Hours'));
		o.value('1d', _('Once Daily (04:00 AM)'));
		o.value('1w', _('Once Weekly (Sunday 04:00 AM)'));
		o.default = '6h';

		o = s.taboption('general', form.Value, 'max_nodes_to_test', _('Max Candidate Nodes'), _('Number of lowest-latency nodes to test deeply via ephemeral port (guards CPU)'));
		o.datatype = 'uinteger';
		o.default = '5';

		// --- TAB 3: FAILSAFE & ANTI-BRICK ---
		o = s.taboption('failsafe', form.Flag, 'failsafe_enabled', _('Emergency Watchdog'), _('Rate-based watchdog. It only acts on a confirmed low success rate; the actual bypass is a separate opt-in below.'));
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('failsafe', form.Value, 'failsafe_loss_threshold', _('Failure Threshold'), _('Confirmed low-quality cycles before the optional temporary bypass engages'));
		o.datatype = 'uinteger';
		o.default = '3';


		o = s.taboption('failsafe', form.Value, 'direct_interface', _('Direct Interface'), _('Physical WAN interface used for direct benchmarking'));
		o.default = 'wan';

		o = s.taboption('failsafe', form.ListValue, 'failsafe_check_interval', _('Watchdog Interval'), _('How often the quality sampler runs in the background'));
		o.value('1m', _('Every 1 Minute'));
		o.value('2m', _('Every 2 Minutes (Recommended)'));
		o.value('5m', _('Every 5 Minutes'));
		o.value('10m', _('Every 10 Minutes'));
		o.default = '2m';

		// --- TAB 4: QUALITY & FAILOVER ---
		o = s.taboption('quality', form.Value, 'health_probe_count', _('Probes per Cycle'),
			_('HTTPS probes through the ACTIVE tunnel each cycle. The default of six makes the percentages meaningful (5/6, 4/6, ...).'));
		o.datatype = 'range(2,12)';
		o.default = '6';

		o = s.taboption('quality', form.Value, 'health_min_success_pct', _('Healthy Threshold (%)'),
			_('Success rate at or above this value is reported as HEALTHY.'));
		o.datatype = 'range(50,100)';
		o.default = '80';

		o = s.taboption('quality', form.Value, 'health_degrade_pct', _('Degraded Threshold (%)'),
			_('Below the healthy threshold but at or above this value is DEGRADED; below it is BROKEN.'));
		o.datatype = 'range(1,99)';
		o.default = '50';

		o = s.taboption('quality', form.Value, 'health_confirm_cycles', _('Confirm Cycles'),
			_('Consecutive low-quality cycles required before any action is taken (hysteresis).'));
		o.datatype = 'range(1,10)';
		o.default = '2';

		o = s.taboption('quality', form.Flag, 'health_auto_failover', _('Automatic Failover'),
			_('Switch to the next candidate node when quality stays low. OFF by default: a failover restarts PassWall 2 and briefly interrupts every client.'));
		o.default = '0';
		o.rmempty = false;

		o = s.taboption('quality', form.Value, 'health_targets', _('Probe Targets'),
			_('Comma separated HTTPS endpoints. A target that fails two cycles in a row while others succeed is quarantined for 30 minutes instead of skewing the rate.'));
		o.placeholder = 'https://cp.cloudflare.com/generate_204,https://www.google.com/generate_204,https://connectivitycheck.gstatic.com/generate_204';

		o = s.taboption('quality', form.Value, 'health_history_size', _('History Size'),
			_('How many quality samples to keep in the sliding history (at one sample every 2 minutes, 720 is one day).'));
		o.datatype = 'range(24,10000)';
		o.default = '720';

		o = s.taboption('quality', form.Value, 'failsafe_recover_after', _('Bypass Recovery (minutes)'),
			_('If the optional temporary bypass is used, this is when PassWall 2 is automatically re-enabled.'));
		o.datatype = 'range(1,120)';
		o.default = '15';

		o = s.taboption('quality', form.Flag, 'failsafe_emergency_disable', _('Allow Temporary Bypass'),
			_('Last resort only: disable PassWall 2 when the tunnel stays broken while the direct WAN link is fine. Always re-enabled automatically by a detached timer.'));
		o.default = '0';
		o.rmempty = false;

		// Attach Event Listeners to Buttons after render
		var view_node = m.render();
		view_node.then(function(node) {
			function startQualityPoll() {
				var el = document.querySelector('#pws-quality');
				if (!el || el._pwsPollStarted) return;
				el._pwsPollStarted = true;
				var lastTs = (health_data && health_data.timestamp) ? health_data.timestamp : '';

				var timer = setInterval(function() {
					var cur = document.querySelector('#pws-quality');
					if (!cur || !document.body.contains(cur)) {
						clearInterval(timer);
						return;
					}
					fs.read('/var/run/pwsentinel/health.json').catch(function() {
						return fs.read('/tmp/run/pwsentinel/health.json');
					}).then(function(raw) {
						if (!raw || typeof(raw) !== 'string') return;
						var hd = null;
						try { hd = JSON.parse(raw); } catch(e) { return; }
						if (!hd || !hd.verdict || hd.timestamp === lastTs) return;
						lastTs = hd.timestamp;
						var target = document.querySelector('#pws-quality');
						if (target) target.innerHTML = buildQualityHtml(hd);
					}).catch(function() {});
				}, 30000);
			}

			function setupButtons(root) {
				if (!root) return;
				var btnBench = root.querySelector('#btn-run-bench');
				var btnHealth = root.querySelector('#btn-run-health');
				var btnApply = root.querySelector('#btn-apply-rec');
				var btnRollback = root.querySelector('#btn-rollback');

				if (btnBench && !btnBench._sentinel_bound) {
					btnBench._sentinel_bound = true;
					btnBench.addEventListener('click', function(ev) {
						ev.preventDefault();
						var outputPre = E('pre', {
							'style': 'max-height:420px; overflow-y:auto; background:#181818; color:#38ef7d; padding:12px; border-radius:6px; font-size:0.85em; font-family:monospace; white-space:pre-wrap; margin-top:10px;'
						}, _('Initiating background benchmark engine...\n'));

						var modalStatus = E('p', { 'class': 'spinning' }, _('Benchmarking PassWall nodes and 50 direct DNS servers directly via WAN. Please wait...'));

						ui.showModal(_('Running Isolated Benchmark...'), [
							modalStatus,
							outputPre
						]);

						// 1. Trigger background benchmark via native ubus exec (immune to HTTP script_timeout)
						fs.exec('/usr/bin/pwsentinel', ['start-bench']).then(function(res) {
							if (res && res.code !== 0) {
								throw new Error(res.stderr || ('Command exited with code ' + res.code));
							}

							var pollTimer = null;
							var pollCount = 0;
							var isFinished = false;

							var showFinishedModal = function() {
								if (isFinished) return;
								isFinished = true;
								if (pollTimer) clearInterval(pollTimer);
								modalStatus.className = '';
								modalStatus.innerHTML = '<span style="color:#28a745; font-weight:bold;">✔ ' + _('Benchmark completed successfully!') + '</span>';
								ui.showModal(_('Benchmark Finished'), [
									modalStatus,
									outputPre,
									E('div', { 'class': 'right', 'style': 'margin-top:12px;' }, [
										E('button', {
											'class': 'btn btn-primary',
											'click': function() { location.reload(); }
										}, _('Refresh View & Show Tables'))
									])
								]);
							};

							var checkPoll = function() {
								pollCount++;
								if (!document.body.contains(outputPre)) {
									if (pollTimer) clearInterval(pollTimer);
									return;
								}
								fs.read('/var/run/pwsentinel/benchmark.log').catch(function() {
									return fs.read('/tmp/run/pwsentinel/benchmark.log');
								}).then(function(logContent) {
									if (logContent && typeof(logContent) === 'string') {
										outputPre.textContent = logContent.replace('=== __BENCHMARK_COMPLETE__ ===', '');
										outputPre.scrollTop = outputPre.scrollHeight;

										if (logContent.indexOf('__BENCHMARK_COMPLETE__') !== -1) {
											showFinishedModal();
											return;
										}
									}

									// Every 5 polls, check daemon status as fallback
									if (pollCount % 5 === 0 && pollCount > 10) {
										fs.exec('/usr/bin/pwsentinel', ['bench-status']).then(function(statusRes) {
											if (statusRes && statusRes.stdout && statusRes.stdout.trim() === 'IDLE') {
												showFinishedModal();
											}
										}).catch(function() {});
									}
								}).catch(function() {});
							};

							pollTimer = setInterval(checkPoll, 1000);
							checkPoll();
						}).catch(function(err) {
							ui.addNotification(null, E('p', _('Failed to start benchmark: ') + (err.message || err)), 'error');
							ui.hideModal();
						});
					});
				}

				if (btnHealth && !btnHealth._sentinel_bound) {
					btnHealth._sentinel_bound = true;
					btnHealth.addEventListener('click', function(ev) {
						ev.preventDefault();
						var hOut = E('pre', {
							'style': 'max-height:360px; overflow-y:auto; background:#181818; color:#38ef7d; padding:12px; border-radius:6px; font-size:0.85em; font-family:monospace; white-space:pre-wrap; margin-top:10px;'
						}, _('Sampling the active tunnel...\n'));

						var hStatus = E('p', { 'class': 'spinning' }, _('Sending HTTPS probes through the live PassWall 2 path (a few seconds)...'));

						ui.showModal(_('Measuring Active Path Quality...'), [hStatus, hOut]);

						fs.exec('/usr/bin/pwsentinel', ['start-health']).then(function(res) {
							if (res && res.code !== 0) {
								throw new Error(res.stderr || ('Command exited with code ' + res.code));
							}

							var hTimer = null;
							var hCount = 0;
							var hDone = false;

							var hFinish = function() {
								if (hDone) return;
								hDone = true;
								if (hTimer) clearInterval(hTimer);
								hStatus.className = '';
								hStatus.innerHTML = '<span style="color:#28a745; font-weight:bold;">✔ ' + _('Quality sample complete.') + '</span>';
								ui.showModal(_('Health Sample Finished'), [
									hStatus,
									hOut,
									E('div', { 'class': 'right', 'style': 'margin-top:12px;' }, [
										E('button', {
											'class': 'btn btn-primary',
											'click': function() { location.reload(); }
										}, _('Refresh View'))
									])
								]);
							};

							var hPoll = function() {
								hCount++;
								if (!document.body.contains(hOut)) {
									if (hTimer) clearInterval(hTimer);
									return;
								}
								fs.read('/var/run/pwsentinel/health.log').catch(function() { return fs.read('/tmp/run/pwsentinel/health.log'); }).then(function(logContent) {
									if (logContent && typeof(logContent) === 'string') {
										hOut.textContent = logContent.replace('=== __HEALTH_COMPLETE__ ===', '');
										hOut.scrollTop = hOut.scrollHeight;
										if (logContent.indexOf('__HEALTH_COMPLETE__') !== -1) {
											hFinish();
											return;
										}
									}

									if (hCount % 5 === 0 && hCount > 6) {
										fs.exec('/usr/bin/pwsentinel', ['health-status']).then(function(statusRes) {
											if (statusRes && statusRes.stdout && statusRes.stdout.trim() === 'IDLE') {
												hFinish();
											}
										}).catch(function() {});
									}
								}).catch(function() {});
							};

							hTimer = setInterval(hPoll, 1000);
							hPoll();
						}).catch(function(err) {
							ui.addNotification(null, E('p', _('Failed to sample quality: ') + (err.message || err)), 'error');
							ui.hideModal();
						});
					});
				}

				if (btnApply && !btnApply._sentinel_bound) {
					btnApply._sentinel_bound = true;
					btnApply.addEventListener('click', function(ev) {
						ev.preventDefault();
						var applyPre = E('pre', {
							'style': 'max-height:360px; overflow-y:auto; background:#181818; color:#38ef7d; padding:12px; border-radius:6px; font-size:0.85em; font-family:monospace; white-space:pre-wrap; margin-top:10px;'
						}, _('Initiating background configuration apply...\n'));

						var applyStatus = E('p', { 'class': 'spinning' }, _('Applying best node and DNS to PassWall 2 with safety snapshot and armed rollback...'));

						ui.showModal(_('Applying Recommendation...'), [
							applyStatus,
							applyPre
						]);

						fs.exec('/usr/bin/pwsentinel', ['start-apply']).then(function(res) {
							if (res && res.code !== 0) {
								throw new Error(res.stderr || ('Command exited with code ' + res.code));
							}

							var applyPollTimer = null;
							var applyPollCount = 0;
							var isApplyFinished = false;

							var showApplyFinished = function(isSuccess) {
								if (isApplyFinished) return;
								isApplyFinished = true;
								if (applyPollTimer) clearInterval(applyPollTimer);
								applyStatus.className = '';
								applyStatus.innerHTML = isSuccess ?
									'<span style="color:#28a745; font-weight:bold;">✔ ' + _('Applied and verified successfully!') + '</span>' :
									'<span style="color:#ffc107; font-weight:bold;">⚠ ' + _('Apply completed with warning / rollback.') + '</span>';
								ui.showModal(_('Apply Finished'), [
									applyStatus,
									applyPre,
									E('div', { 'class': 'right', 'style': 'margin-top:12px;' }, [
										E('button', {
											'class': 'btn btn-primary',
											'click': function() { location.reload(); }
										}, _('Done & Refresh View'))
									])
								]);
							};

							var checkApplyPoll = function() {
								applyPollCount++;
								if (!document.body.contains(applyPre)) {
									if (applyPollTimer) clearInterval(applyPollTimer);
									return;
								}
								fs.read('/var/run/pwsentinel/apply.log').catch(function() {
									return fs.read('/tmp/run/pwsentinel/apply.log');
								}).then(function(logContent) {
									if (logContent && typeof(logContent) === 'string') {
										applyPre.textContent = logContent.replace('=== __APPLY_COMPLETE__ ===', '');
										applyPre.scrollTop = applyPre.scrollHeight;

										if (logContent.indexOf('__APPLY_COMPLETE__') !== -1) {
											var isSuccess = (logContent.indexOf('SUCCESS') !== -1);
											showApplyFinished(isSuccess);
											return;
										}
									}

									// Every 5 polls, check daemon status as fallback
									if (applyPollCount % 5 === 0 && applyPollCount > 8) {
										fs.exec('/usr/bin/pwsentinel', ['apply-status']).then(function(statusRes) {
											if (statusRes && statusRes.stdout && statusRes.stdout.trim() === 'IDLE') {
												showApplyFinished(true);
											}
										}).catch(function() {});
									}
								}).catch(function() {});
							};

							applyPollTimer = setInterval(checkApplyPoll, 1000);
							checkApplyPoll();
						}).catch(function(err) {
							ui.addNotification(null, E('p', _('Failed to start apply: ') + (err.message || err)), 'error');
							ui.hideModal();
						});
					});
				}

				if (btnRollback && !btnRollback._sentinel_bound) {
					btnRollback._sentinel_bound = true;
					btnRollback.addEventListener('click', function(ev) {
						ev.preventDefault();
						if (!confirm(_('Are you sure you want to rollback PassWall 2 to the previous safety snapshot? A full restart takes ~40s.'))) return;

						// Background rollback: a synchronous fs.exec would hit the
						// 30s rpcd pipe timeout while PassWall 2 restarts.
						var rOut = E('pre', {
							'style': 'max-height:300px; overflow-y:auto; background:#181818; color:#38ef7d; padding:12px; border-radius:6px; font-size:0.85em; font-family:monospace; white-space:pre-wrap; margin-top:10px;'
						}, _('Initiating background rollback...\n'));
						var rStatus = E('p', { 'class': 'spinning' }, _('Restoring the previous snapshot and restarting PassWall 2...'));

						ui.showModal(_('Rolling Back...'), [rStatus, rOut]);

						fs.exec('/usr/bin/pwsentinel', ['start-rollback']).then(function(res) {
							if (res && res.code !== 0) {
								throw new Error(res.stderr || ('Command exited with code ' + res.code));
							}

							var rTimer = null;
							var rCount = 0;
							var rDone = false;

							var rFinish = function(isSuccess) {
								if (rDone) return;
								rDone = true;
								if (rTimer) clearInterval(rTimer);
								rStatus.className = '';
								rStatus.innerHTML = isSuccess ?
									'<span style="color:#28a745; font-weight:bold;">✔ ' + _('Rollback completed.') + '</span>' :
									'<span style="color:#dc3545; font-weight:bold;">✖ ' + _('Rollback failed; see log below.') + '</span>';
								ui.showModal(_('Rollback Finished'), [
									rStatus,
									rOut,
									E('div', { 'class': 'right', 'style': 'margin-top:12px;' }, [
										E('button', {
											'class': 'btn btn-primary',
											'click': function() { location.reload(); }
										}, _('Refresh View'))
									])
								]);
							};

							var rPoll = function() {
								rCount++;
								if (!document.body.contains(rOut)) {
									if (rTimer) clearInterval(rTimer);
									return;
								}
								fs.read('/var/run/pwsentinel/rollback.log').catch(function() {
									return fs.read('/tmp/run/pwsentinel/rollback.log');
								}).then(function(logContent) {
									if (logContent && typeof(logContent) === 'string') {
										rOut.textContent = logContent.replace('=== __ROLLBACK_COMPLETE__ ===', '');
										rOut.scrollTop = rOut.scrollHeight;
										if (logContent.indexOf('__ROLLBACK_COMPLETE__') !== -1) {
											rFinish(logContent.indexOf('Successfully rolled back') !== -1);
											return;
										}
									}
									if (rCount % 5 === 0 && rCount > 8) {
										fs.exec('/usr/bin/pwsentinel', ['rollback-status']).then(function(statusRes) {
											if (statusRes && statusRes.stdout && statusRes.stdout.trim() === 'IDLE') {
												rFinish(true);
											}
										}).catch(function() {});
									}
								}).catch(function() {});
							};

							rTimer = setInterval(rPoll, 1000);
							rPoll();
						}).catch(function(err) {
							ui.addNotification(null, E('p', _('Failed to start rollback: ') + (err.message || err)), 'error');
							ui.hideModal();
						});
					});
				}
			}

			setupButtons(node);
			startQualityPoll();
			setTimeout(function() { setupButtons(document); startQualityPoll(); }, 200);
		});

		return view_node;
	},

	handleSaveApply: function(ev, mode) {
		return this.super('handleSaveApply', [ev, mode]).then(function() {
			return fs.exec('/etc/init.d/pwsentinel', ['restart']).catch(function(err) {
				ui.addNotification(null, E('p', _('Settings saved, but reloading the scheduler failed: ') + (err.message || err)), 'error');
			});
		});
	}
});
