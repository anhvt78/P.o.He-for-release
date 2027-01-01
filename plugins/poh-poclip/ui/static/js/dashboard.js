const TIER_ICON={T0:"",T1:"🟢",T2:"🟡",T3:"🔴"},TIER_LABEL={T0:"T0",T1:"T1",T2:"T2",T3:"T3"};let _autoRefreshTimer=null,_wnmZoneData=null,_wnmLayerFilter="all";function escHtml(t){return t==null?"":String(t).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;")}function fmtHours(t){if(t==null)return"—";const e=Math.abs(t);return e<1?`${Math.round(e*60)}ph`:`${e.toFixed(1)}h`}function alertBadge(t){return t==="critical"?'<span class="alert-critical">🔴 Critical</span>':t==="warning"?'<span class="alert-warn">🟡 Warning</span>':'<span class="alert-ok">🟢 OK</span>'}function zoneErrorHtml(t){return`<div style="color:#dc2626;padding:0.75rem;background:#fef2f2;border-radius:6px;font-size:0.85rem;">
    ⚠ Lỗi lấy dữ liệu: ${escHtml(t)}
  </div>`}async function loadDashboard(t){const e=document.getElementById("db-spinner"),s=document.getElementById("db-generated-at");e.style.display="inline";try{const n="/api/v1/dashboard/executive"+(t?"?refresh=true":""),r=await fetch(n),a=await r.json();if(!r.ok){showToast("Lỗi tải dashboard: "+(a.detail?.error||r.status));return}renderSystemHealth(a.system_health),renderFinanceRunway(a.finance_runway),renderBottlenecks(a.bottlenecks),renderWhatNeedsMe(a.whatneeds_me),renderCompliance(a.compliance),renderAudit(a.audit),renderMeetings(a.meetings),a.generated_at&&(s.textContent="Cập nhật lúc: "+a.generated_at.replace("T"," ").replace("Z"," UTC"))}catch(n){showToast("Lỗi kết nối: "+n.message)}finally{e.style.display="none"}}function renderSystemHealth(t){const e=document.getElementById("zone-system-health");if(!t||t.status==="error"){e.innerHTML=zoneErrorHtml(t?.message||"");return}const s=t.heartbeat||{};e.innerHTML=`
    <div class="db-zone-row">
      ${alertBadge(t.alert_level)}
    </div>
    <table class="db-table">
      <tr><td>Heartbeat (active nodes)</td>
          <td>Tổng: <b>${s.total||0}</b> | 🟢 ${s.thức||0} thức | ⚫ ${s.ngủ||0} ngủ | 🔴 ${s.stale||0} stale</td></tr>
      <tr><td>Contracts đang thực hiện</td><td><b>${t.contracts_in_progress||0}</b></td></tr>
      <tr><td>Contracts chờ review</td>
          <td><b>${t.contracts_pending_review||0}</b>
            <a href="/approval-queue" class="db-link">→ Approval Queue</a></td></tr>
      <tr><td>Event Bus DLQ</td><td><b>${t.eventbus_dlq||0}</b></td></tr>
      <tr><td>Events expired (24h)</td><td><b>${t.eventbus_expired_24h||0}</b></td></tr>
    </table>
    <div class="db-drill"><a href="/org-chart" class="db-link">→ Org Chart</a></div>
  `}function renderFinanceRunway(t){const e=document.getElementById("zone-finance-runway");if(!t||t.status==="error"){e.innerHTML=zoneErrorHtml(t?.message||"");return}const s=t.roas_30d!==null&&t.roas_30d!==void 0?t.roas_30d.toFixed(2):"—",n=t.days_until_limit!==null&&t.days_until_limit!==void 0?t.days_until_limit+" ngày":"—";e.innerHTML=`
    <div class="db-zone-row">
      ${alertBadge(t.alert_level)}
      ${t.emergency_stop_active_count>0?'<span class="alert-critical">🚨 Emergency Stop ACTIVE</span>':""}
    </div>
    <table class="db-table">
      <tr><td>Chi tiêu 7 ngày</td><td><b>$${(t.spend_7d_usd||0).toFixed(2)}</b></td></tr>
      <tr><td>Chi tiêu 30 ngày</td><td><b>$${(t.spend_30d_usd||0).toFixed(2)}</b></td></tr>
      <tr><td>Doanh thu 30 ngày</td><td><b>$${(t.revenue_30d_usd||0).toFixed(2)}</b></td></tr>
      <tr><td>ROAS (30 ngày)</td><td><b>${s}</b></td></tr>
      <tr><td>Runway</td><td><b>${n}</b></td></tr>
      <tr><td>Budget policies</td><td><b>${t.policy_count||0}</b>
          (${t.emergency_stop_active_count||0} emergency stop)</td></tr>
    </table>
    <div class="db-drill"><a href="/budget" class="db-link">→ Budget View</a></div>
  `}function renderBottlenecks(t){const e=document.getElementById("zone-bottlenecks");if(!t||t.status==="error"){e.innerHTML=zoneErrorHtml(t?.message||"");return}if(!Array.isArray(t)||t.length===0){e.innerHTML='<div style="color:#16a34a;padding:0.5rem;">✅ Không có điểm nghẽn.</div>';return}const s=t.slice(0,10).map(n=>`
    <tr>
      <td>${escHtml(n.group)}</td>
      <td><span class="status-pill s-${escHtml(n.status)}">${escHtml(n.status)}</span></td>
      <td>${n.count}</td>
      <td>${fmtHours(n.oldest_hours)}</td>
      <td>${fmtHours(n.avg_hours)}</td>
      <td>${fmtHours(n.p50_hours)}</td>
      <td>${fmtHours(n.p95_hours)}</td>
    </tr>`).join("");e.innerHTML=`
    <table class="db-table">
      <thead><tr>
        <th>Nhóm</th><th>Trạng thái</th><th>SL</th>
        <th>Cũ nhất</th><th>TB</th><th>P50</th><th>P95</th>
      </tr></thead>
      <tbody>${s}</tbody>
    </table>
  `}function ensureLayerFilter(){const t=document.getElementById("zone-whatneeds-me");if(!t)return;const e=t.closest(".db-zone-card");if(!e)return;const s=e.querySelector(".db-zone-header");if(!s||s.querySelector("#gs-layer-filter"))return;const n=document.createElement("span");n.style.cssText="margin-left:auto;display:inline-flex;align-items:center;gap:0.3rem;";const r=document.createElement("span");r.textContent="Tầng giám sát:",r.style.cssText="font-size:0.75rem;color:#475569;font-weight:600;white-space:nowrap;";const a=document.createElement("select");a.id="gs-layer-filter",a.style.cssText="font-size:0.75rem;padding:0.15rem 0.3rem;border:1px solid #cbd5e1;border-radius:4px;background:#fff;cursor:pointer;",[{value:"all",label:"Tầng giám sát: Tất cả"},{value:"T1",label:"T1 · Hệ thống"},{value:"T2",label:"T2 · Vận hành"},{value:"T3",label:"T3 · Nghiệp vụ"}].forEach(function(i){const d=document.createElement("option");d.value=i.value,d.textContent=i.label,a.appendChild(d)}),a.value=_wnmLayerFilter,a.onchange=function(){_wnmLayerFilter=this.value,renderWhatNeedsMeBody()},n.appendChild(r),n.appendChild(a),s.appendChild(n)}function renderWhatNeedsMeBody(){const t=document.getElementById("zone-whatneeds-me"),e=_wnmZoneData.items||[],s=_wnmZoneData.overdue_count||0,r=`
    <div class="db-zone-row">
      <span>Tổng chờ duyệt: <b>${_wnmZoneData.total_pending||0}</b></span>
      ${s>0?`<span class="alert-critical">⚠ ${s} quá hạn</span>`:""}
      <a href="/approval-queue" class="db-link">→ Xem tất cả</a>
    </div>`;if(e.length===0){t.innerHTML=r+'<div style="color:#16a34a;padding:0.5rem;">✅ Hàng đợi trống.</div>';return}const a=_wnmLayerFilter==="all"?e:e.filter(function(d){const l=parseGsTag(d.title);return l&&l.tier===_wnmLayerFilter});if(a.length===0){t.innerHTML=r+'<div style="color:#64748b;padding:0.5rem;font-size:0.85rem;">Không có mục nào cho tầng đang lọc.</div>';return}const i=a.slice(0,5).map(function(d){const l=d.risk_tier||"",o=TIER_ICON[l]||l,c=d.hours_remaining,u=c<0?"overdue":"",h=c<0?`⚠ Quá hạn ${fmtHours(-c)}`:`⏱ Còn ${fmtHours(c)}`;return`
    <div class="card" id="wnm-${escHtml(d.id)}">
      <div class="card-header">
        <span class="card-type">${escHtml(d.request_type)}</span>
        <span class="tier-badge tier-${escHtml(l)}">${o} ${escHtml(l)}</span>
      </div>
      <div class="card-agent">${renderGsChip(d.title)}${escHtml(d.title)}</div>
      <div class="card-agent" style="font-size:0.78rem;color:#64748b;">
        by ${escHtml(d.requester_id)}
      </div>
      <span class="status-pill s-${escHtml(d.status)}">${escHtml(d.status)}</span>
      <div class="card-sla ${u}">${h} — SLA: ${escHtml(d.sla_deadline)}</div>
      <div class="actions" style="margin-top:0.6rem;">
        <button class="btn btn-approve" onclick="doDecide('${escHtml(d.id)}','approved')">✓ Duyệt</button>
        <button class="btn btn-reject"  onclick="doDecide('${escHtml(d.id)}','rejected')">✗ Từ chối</button>
        <button class="btn btn-changes" onclick="doDecide('${escHtml(d.id)}','changes_requested')">✏ Yêu cầu chỉnh sửa</button>
        <button class="btn btn-escalate" onclick="doDecide('${escHtml(d.id)}','escalated')">↑ Escalate</button>
      </div>
    </div>`}).join("");t.innerHTML=r+i}function renderWhatNeedsMe(t){ensureLayerFilter();const e=document.getElementById("zone-whatneeds-me");if(!t||t.status==="error"){e.innerHTML=zoneErrorHtml(t?.message||"");return}_wnmZoneData=t,renderWhatNeedsMeBody()}function renderCompliance(t){const e=document.getElementById("zone-compliance");if(!t||t.status==="error"){e.innerHTML=zoneErrorHtml(t?.message||"");return}e.innerHTML=`
    <table class="db-table">
      <tr><td>Contracts có Goal ID</td><td><b>${(t.goal_link_pct||0).toFixed(1)}%</b></td></tr>
      <tr><td>Contracts done có evidence</td><td><b>${(t.evidence_done_pct||0).toFixed(1)}%</b></td></tr>
      <tr><td>Override rate (Chairman vs Compliance)</td><td><b>${(t.override_rate_pct||0).toFixed(1)}%</b></td></tr>
      <tr><td>VETO trong 30 ngày</td><td><b>${t.veto_count_30d||0}</b></td></tr>
    </table>
    <div class="db-drill">
      <a href="/goal-tree" class="db-link">→ Goal Tree</a>
      <a href="/org-chart" class="db-link">→ Org Chart (VETO)</a>
    </div>
  `}function renderAudit(t){const e=document.getElementById("zone-audit");if(!t||t.status==="error"){e.innerHTML=zoneErrorHtml(t?.message||"");return}const s=t.findings||[],n=t.tips||[],r=s.slice(0,5).map(i=>`
    <tr>
      <td>${i.severity==="critical"?"🔴":i.severity==="warn"?"🟡":"ℹ"} ${escHtml(i.severity)}</td>
      <td>${escHtml(i.category)}</td>
      <td>${escHtml(i.description?.substring(0,80))}${i.description?.length>80?"…":""}</td>
      <td><span class="status-pill s-${escHtml(i.status)}">${escHtml(i.status)}</span></td>
    </tr>`).join(""),a=n.slice(0,3).map(i=>`
    <tr>
      <td>${escHtml(i.tip_id)}</td>
      <td>${escHtml(i.subject)}</td>
      <td><span class="status-pill s-${escHtml(i.status)}">${escHtml(i.status)}</span></td>
    </tr>`).join("");e.innerHTML=`
    <div class="db-zone-row">
      ${alertBadge(t.alert_level)}
      <span>Đang điều tra: <b>${t.investigation_count||0}</b></span>
    </div>
    ${s.length>0?`
      <div style="font-size:0.8rem;font-weight:700;color:#475569;margin:0.5rem 0 0.25rem;">Audit Findings (${s.length})</div>
      <table class="db-table">
        <thead><tr><th>Mức độ</th><th>Danh mục</th><th>Mô tả</th><th>Trạng thái</th></tr></thead>
        <tbody>${r}</tbody>
      </table>`:'<div style="color:#16a34a;font-size:0.85rem;">✅ Không có findings.</div>'}
    ${n.length>0?`
      <div style="font-size:0.8rem;font-weight:700;color:#475569;margin:0.5rem 0 0.25rem;">Tố giác (${n.length})</div>
      <table class="db-table">
        <thead><tr><th>ID</th><th>Chủ đề</th><th>Trạng thái</th></tr></thead>
        <tbody>${a}</tbody>
      </table>`:""}
  `}function renderMeetings(t){const e=document.getElementById("zone-meetings");if(!t||t.status==="error"){e.innerHTML=zoneErrorHtml(t?.message||"");return}const s=t.in_progress_meetings||[],n=s.slice(0,5).map(r=>`
    <tr>
      <td>${escHtml(r.title)}</td>
      <td><span class="status-pill s-${escHtml(r.status)}">${escHtml(r.status)}</span></td>
      <td>${escHtml(r.start_time||"—")}</td>
      <td>${r.open_action_items||0}</td>
    </tr>`).join("");e.innerHTML=`
    <div class="db-zone-row">
      ${alertBadge(t.alert_level)}
      <span>Cuộc họp draft: <b>${t.total_meetings_draft||0}</b></span>
      <span>Action items mở: <b>${t.open_action_items_total||0}</b></span>
    </div>
    ${s.length>0?`
      <table class="db-table">
        <thead><tr><th>Tiêu đề</th><th>Trạng thái</th><th>Bắt đầu</th><th>Action items</th></tr></thead>
        <tbody>${n}</tbody>
      </table>`:'<div style="color:#94a3b8;font-size:0.85rem;">Không có cuộc họp đang diễn ra.</div>'}
  `}async function doDecide(t,e){let s=null;if(!((e==="rejected"||e==="changes_requested")&&(s=prompt(e==="rejected"?"Lý do từ chối:":"Nội dung yêu cầu chỉnh sửa:",""),s===null)))try{const n=await fetch(`/api/v1/approvals/${encodeURIComponent(t)}/decide`,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({decision:e,reason:s,actor:"chu_tich"})}),r=await n.json();if(!n.ok){const a=r.detail?.error||n.status;showToast(`Lỗi: ${a}`);return}showToast(`✓ Đã ${e} — ID: ${t}`),setTimeout(()=>loadWhatNeedsMeZone(),500)}catch(n){showToast("Lỗi kết nối: "+n.message)}}async function loadWhatNeedsMeZone(){try{const t=await fetch("/api/v1/dashboard/whatneeds-me"),e=await t.json();t.ok&&renderWhatNeedsMe(e)}catch{}}function showToast(t){const e=document.getElementById("db-toast");e.textContent=t,e.classList.add("show"),setTimeout(()=>e.classList.remove("show"),3500)}function startAutoRefresh(){_autoRefreshTimer&&clearInterval(_autoRefreshTimer),_autoRefreshTimer=setInterval(()=>loadDashboard(!1),6e4)}document.addEventListener("DOMContentLoaded",()=>{ensureLayerFilter(),loadDashboard(!1),startAutoRefresh()});
