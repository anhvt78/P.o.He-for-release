"use strict";const API="/api/approval-queue";let currentId=null,allItems=[];function toast(e,a=!1){const t=document.getElementById("toast");t.textContent=e,t.className="toast show"+(a?" error":""),clearTimeout(t._timer),t._timer=setTimeout(()=>{t.className="toast"},3e3)}function statusPill(e){return`<span class="status-pill s-${e}">${e}</span>`}function tierBadge(e){return`<span class="tier-badge tier-${e}">${e}</span>`}function formatSLA(e){if(!e)return"—";const a=new Date(e),t=a<new Date,s=a.toLocaleString("vi-VN",{dateStyle:"short",timeStyle:"short"});return`<span class="card-sla${t?" overdue":""}">${t?"⚠ ":""}${s}</span>`}function jsonBlock(e){if(!e)return"—";try{const a=typeof e=="string"?JSON.parse(e):e;return`<div class="json-block">${JSON.stringify(a,null,2)}</div>`}catch{return`<div class="json-block">${e}</div>`}}function rowTitleText(e){return e.title||e.raw_message||e.affected_summary||e.request_type||""}async function api(e,a="GET",t=null){const s={method:a,headers:{"Content-Type":"application/json"}};t!==null&&(s.body=JSON.stringify(t));const n=await fetch(API+e,s),i=await n.json().catch(()=>({}));if(!n.ok)throw Object.assign(new Error(i?.detail?.error||i?.detail||"API error"),{status:n.status});return i}async function loadQueue(){const e=document.getElementById("filterStatus").value,a=document.getElementById("filterTier").value,t=new URLSearchParams;e&&t.set("status",e),a&&t.set("risk_tier",a);const s=document.getElementById("queueList");s.innerHTML='<div class="loading">Đang tải…</div>';try{const n=await api("?"+t.toString());allItems=n.items||[],document.getElementById("totalCount").textContent=n.total??allItems.length,renderList(allItems)}catch(n){s.innerHTML=`<div class="empty">Lỗi: ${n.message}</div>`}}function renderList(e){const a=document.getElementById("queueList");if(!e.length){a.innerHTML='<div class="empty">Không có request nào.</div>';return}a.innerHTML=e.map(t=>{const s=t.id===currentId?" selected":"",n=renderGsChip(rowTitleText(t));return`<div class="card${s}" data-id="${t.id}" onclick="selectItem('${t.id}')">
      <div class="card-header">
        <span class="card-type">${n}${t.request_type||"—"}</span>
        ${tierBadge(t.risk_tier)}
      </div>
      <div class="card-agent">${t.requester_agent_id}</div>
      ${statusPill(t.status)}
      ${formatSLA(t.sla_deadline)}
    </div>`}).join("")}async function selectItem(e){currentId=e,document.querySelectorAll(".card").forEach(t=>t.classList.toggle("selected",t.dataset.id===e));const a=document.getElementById("detailPanel");a.innerHTML='<div class="loading">Đang tải chi tiết…</div>';try{const t=await api(`/${e}`);renderDetail(t)}catch(t){a.innerHTML=`<div class="placeholder">Lỗi: ${t.message}</div>`}}function renderDetail(e){const a=document.getElementById("detailPanel");a.innerHTML=`
    <div class="detail-card">
      <h2>${e.request_type} ${tierBadge(e.risk_tier)} ${statusPill(e.status)}</h2>
      <div class="detail-grid">
        <div class="field"><label>ID</label><span>${e.id}</span></div>
        <div class="field"><label>Requester</label><span>${e.requester_agent_id}</span></div>
        <div class="field"><label>Correlation ID</label><span>${e.correlation_id||"—"}</span></div>
        <div class="field"><label>SLA Deadline</label><span>${e.sla_deadline||"—"}</span></div>
        <div class="field"><label>Budget Còn Lại</label><span>${e.budget_remaining!=null?e.budget_remaining.toLocaleString("vi-VN")+" VNĐ":"—"}</span></div>
        <div class="field"><label>Escalation Count</label><span>${e.escalation_count??0}</span></div>
        <div class="field"><label>Compliance Verdict</label><span>${e.compliance_verdict||"—"}</span></div>
        <div class="field"><label>Chairman Decision</label><span>${e.chairman_decision||"—"}</span></div>
        <div class="field"><label>Created At</label><span>${e.created_at||"—"}</span></div>
        <div class="field"><label>Updated At</label><span>${e.updated_at||"—"}</span></div>
      </div>
      <div class="field"><label>Goal Ancestry</label>${jsonBlock(e.goal_ancestry)}</div>
      <div style="margin-top:.75rem" class="field"><label>Evidence Summary</label>${jsonBlock(e.evidence_summary)}</div>
      <div style="margin-top:.75rem" class="field"><label>Affected Summary</label><span>${e.affected_summary||"—"}</span></div>
      <div style="margin-top:.75rem" class="field"><label>Decision Reason</label><span>${e.decision_reason||"—"}</span></div>
      <div class="actions">
        <button class="btn btn-approve" onclick="doApprove()">✓ Approve</button>
        <button class="btn btn-reject" onclick="doReject()">✗ Reject</button>
        <button class="btn btn-changes" onclick="doRequestChanges()">↩ Request Changes</button>
        <button class="btn btn-escalate" onclick="doEscalate()">↑ Escalate</button>
        <button class="btn btn-compliance" onclick="doComplianceVerdict()">🔍 Compliance Verdict</button>
      </div>
    </div>`}async function doApprove(){if(!currentId)return;const e=prompt("Lý do phê duyệt (tùy chọn):");try{const a=await api(`/${currentId}/approve`,"POST",{reason:e});toast(`Đã approve — ${a.approved_at}`),await loadQueue(),currentId&&selectItem(currentId)}catch(a){a.status===409?toast("T2 cần Compliance verdict trước! (ERR-TC07-001)",!0):toast(a.message,!0)}}async function doReject(){if(!currentId)return;const e=prompt("Lý do từ chối (bắt buộc):");if(!e){toast("Reason là bắt buộc khi reject.",!0);return}try{await api(`/${currentId}/reject`,"POST",{reason:e}),toast("Đã reject."),await loadQueue()}catch(a){toast(a.message,!0)}}async function doRequestChanges(){if(!currentId)return;const e=prompt("Nội dung yêu cầu chỉnh sửa:");if(e)try{await api(`/${currentId}/request-changes`,"POST",{changes_requested:e}),toast("Đã yêu cầu chỉnh sửa."),await loadQueue(),selectItem(currentId)}catch(a){toast(a.message,!0)}}async function doEscalate(){if(!currentId)return;const e=prompt("Lý do escalate:");try{const a=await api(`/${currentId}/escalate`,"POST",{reason:e});toast(`Đã escalate (lần ${a.escalation_count}).`),await loadQueue(),selectItem(currentId)}catch(a){toast(a.message,!0)}}async function doComplianceVerdict(){if(!currentId)return;const e=prompt("Verdict (approved / rejected / uncertain):");if(!["approved","rejected","uncertain"].includes(e)){toast("Verdict không hợp lệ.",!0);return}const a=prompt("Rationale (tùy chọn):");try{const t=await api(`/${currentId}/compliance-verdict`,"POST",{verdict:e,rationale:a});toast(`Compliance verdict: ${t.compliance_verdict}`),await loadQueue(),selectItem(currentId)}catch(t){toast(t.message,!0)}}document.addEventListener("DOMContentLoaded",()=>{loadQueue()});
