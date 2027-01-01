"use strict";const PC_API="/api/policy";function toast(t,e=!1){const n=document.getElementById("toast");n.textContent=t,n.className="toast show"+(e?" error":""),clearTimeout(n._timer),n._timer=setTimeout(()=>{n.className="toast"},4e3)}async function api(t,e="GET",n=null){const o={method:e,headers:{"Content-Type":"application/json"}};n!==null&&(o.body=JSON.stringify(n));const a=await fetch(PC_API+t,o),i=await a.json().catch(()=>({}));if(!a.ok&&a.status!==202)throw Object.assign(new Error(i?.detail?.error||i?.detail||"API error"),{status:a.status,detail:i?.detail});return{status:a.status,data:i}}function activeBadge(t){return t?'<span class="badge-active">active</span>':'<span class="badge-inactive">inactive</span>'}function showPendingNotice(t){return`<div class="pending-notice">⏳ Chờ duyệt T2 — approval_request_id: <strong>${t}</strong></div>`}function switchTab(t){document.querySelectorAll(".tab-btn").forEach((e,n)=>{const o=["tool-policy","a2a-grants","sandbox","channel-bindings"];e.classList.toggle("active",o[n]===t)}),document.querySelectorAll(".tab-content").forEach(e=>{e.classList.toggle("active",e.id==="tab-"+t)}),t==="tool-policy"&&loadToolPolicies(),t==="a2a-grants"&&loadA2AGrants(),t==="channel-bindings"&&loadChannelBindings()}async function loadToolPolicies(){const t=document.getElementById("tpProfileFilter").value.trim(),e=t?`?profile_id=${encodeURIComponent(t)}`:"";try{const{data:n}=await api("/tool-policies"+e),o=document.getElementById("tpBody");if(!n.items.length){o.innerHTML='<tr><td colspan="9" class="empty">Không có rule nào.</td></tr>';return}o.innerHTML=n.items.map(a=>`
      <tr>
        <td style="font-family:monospace;font-size:.78rem">${a.id}</td>
        <td>${a.profile_id}</td>
        <td><code>${a.tool_pattern}</code></td>
        <td><span class="badge-${a.policy_action}">${a.policy_action}</span></td>
        <td>${a.scope}</td>
        <td>${a.layer_priority}</td>
        <td>${a.policy_revision}</td>
        <td>${activeBadge(a.active)}</td>
        <td>
          <button class="btn btn-reject" style="padding:.2rem .6rem;font-size:.78rem" onclick="deleteToolPolicy('${a.id}')">Xóa</button>
        </td>
      </tr>`).join("")}catch(n){toast("Lỗi tải tool policies: "+n.message,!0)}}async function createToolPolicy(){const t={profile_id:document.getElementById("tpProfileId").value.trim(),tool_pattern:document.getElementById("tpPattern").value.trim(),policy_action:document.getElementById("tpAction").value,scope:document.getElementById("tpScope").value,layer_priority:parseInt(document.getElementById("tpPriority").value)||100,note:document.getElementById("tpNote").value.trim()||null};if(!t.profile_id||!t.tool_pattern){toast("profile_id và tool_pattern là bắt buộc",!0);return}try{const{status:e,data:n}=await api("/tool-policies","POST",t);e===202?(document.getElementById("tpBody").insertAdjacentHTML("afterend",showPendingNotice(n.approval_request_id)),toast("Thay đổi lớn — chờ duyệt T2: "+n.approval_request_id)):(toast("Đã tạo rule: "+n.id),loadToolPolicies())}catch(e){toast("Lỗi: "+(e.detail?.hint||e.message),!0)}}async function deleteToolPolicy(t){if(confirm("Xác nhận xóa rule "+t+"?"))try{await api("/tool-policies/"+t,"DELETE",{}),toast("Đã xóa (soft) rule "+t),loadToolPolicies()}catch(e){toast("Lỗi: "+e.message,!0)}}async function previewPolicy(){const t=document.getElementById("pvProfileId").value.trim(),e=document.getElementById("pvToolName").value.trim();if(!t||!e){toast("profile_id và tool_name là bắt buộc",!0);return}try{const{data:n}=await api("/tool-policies/preview","POST",{profile_id:t,tool_name:e}),o=n.allowed?"#dcfce7":"#fee2e2",a=n.allowed?"✅ ALLOWED":"❌ DENIED";document.getElementById("pvResult").innerHTML=`
      <div style="background:${o};border-radius:8px;padding:.75rem 1rem;font-size:.875rem;">
        <strong>${a}</strong> — ${n.reason}
        ${n.matched_rule?`<div style="margin-top:.4rem;font-size:.8rem;color:#475569;">Rule: <code>${n.matched_rule.id}</code> (${n.matched_rule.tool_pattern})</div>`:""}
      </div>`}catch(n){toast("Preview lỗi: "+n.message,!0)}}async function loadA2AGrants(){try{const{data:t}=await api("/a2a-grants"),e=document.getElementById("a2aBody");if(!t.items.length){e.innerHTML='<tr><td colspan="7" class="empty">Không có grant nào.</td></tr>';return}e.innerHTML=t.items.map(n=>`
      <tr>
        <td style="font-family:monospace;font-size:.78rem">${n.id}</td>
        <td>${n.from_profile}</td>
        <td>${n.to_profile}</td>
        <td>${n.direction}</td>
        <td style="font-size:.78rem">${n.allowed_operations}</td>
        <td>${activeBadge(n.active)}</td>
        <td>
          <button class="btn btn-reject" style="padding:.2rem .6rem;font-size:.78rem" onclick="revokeA2AGrant('${n.id}')">Thu hồi</button>
        </td>
      </tr>`).join("")}catch(t){toast("Lỗi tải a2a grants: "+t.message,!0)}}async function createA2AGrant(){const t={from_profile:document.getElementById("a2aFrom").value.trim(),to_profile:document.getElementById("a2aTo").value.trim(),direction:document.getElementById("a2aDir").value,note:document.getElementById("a2aNote").value.trim()||null};if(!t.from_profile||!t.to_profile){toast("from_profile và to_profile là bắt buộc",!0);return}try{const{data:e}=await api("/a2a-grants","POST",t);toast("Đã tạo grant: "+e.id),loadA2AGrants()}catch(e){toast("Lỗi: "+e.message,!0)}}async function revokeA2AGrant(t){if(confirm("Xác nhận thu hồi grant "+t+"?"))try{const{status:e,data:n}=await api("/a2a-grants/"+t,"DELETE",{});e===202?toast("Chờ duyệt T2 — approval_request_id: "+n.approval_request_id):(toast("Đã thu hồi grant "+t),loadA2AGrants())}catch(e){toast("Lỗi: "+e.message,!0)}}async function loadSandbox(){const t=document.getElementById("sbProfileId").value.trim();if(!t){toast("Nhập profile_id",!0);return}try{const{data:e}=await api("/sandbox/"+encodeURIComponent(t));document.getElementById("sbResult").innerHTML=`
      <div class="pc-form">
        <div class="detail-grid">
          <div class="field"><label>ID</label><span>${e.id}</span></div>
          <div class="field"><label>profile_id</label><span>${e.profile_id}</span></div>
          <div class="field"><label>sandbox_mode</label><span>${e.sandbox_mode}</span></div>
          <div class="field"><label>backend</label><span>${e.backend}</span></div>
          <div class="field"><label>workspace_access</label><span>${e.workspace_access}</span></div>
          <div class="field"><label>prune_on_exit</label><span>${e.prune_on_exit}</span></div>
        </div>
      </div>`}catch(e){document.getElementById("sbResult").innerHTML=`<div class="empty">Không tìm thấy: ${e.message}</div>`}}async function updateSandbox(){const t=document.getElementById("sbUpdateProfile").value.trim();if(!t){toast("Nhập profile_id",!0);return}const e={},n=document.getElementById("sbMode").value,o=document.getElementById("sbBackend").value.trim(),a=document.getElementById("sbWorkspace").value;n&&(e.sandbox_mode=n),o&&(e.backend=o),a&&(e.workspace_access=a);try{const{status:i,data:d}=await api("/sandbox/"+encodeURIComponent(t),"PUT",e);toast(i===202?"Thay đổi lớn — chờ duyệt T2: "+d.approval_request_id:"Đã cập nhật sandbox cho "+t)}catch(i){toast("Lỗi: "+i.message,!0)}}async function loadChannelBindings(){try{const{data:t}=await api("/channel-bindings"),e=document.getElementById("cbBody");if(!t.items.length){e.innerHTML='<tr><td colspan="6" class="empty">Không có channel binding nào.</td></tr>';return}e.innerHTML=t.items.map(n=>`
      <tr>
        <td style="font-family:monospace;font-size:.78rem">${n.id}</td>
        <td>${n.channel}</td>
        <td>${n.profile_id}</td>
        <td>${n.role||"—"}</td>
        <td>${activeBadge(n.active)}</td>
        <td>
          <button class="btn btn-reject" style="padding:.2rem .6rem;font-size:.78rem" onclick="deleteChannelBinding('${n.id}')">Xóa</button>
        </td>
      </tr>`).join("")}catch(t){toast("Lỗi tải channel bindings: "+t.message,!0)}}async function createChannelBinding(){const t={channel:document.getElementById("cbChannel").value,profile_id:document.getElementById("cbProfileId").value.trim(),role:document.getElementById("cbRole").value.trim()||null,note:document.getElementById("cbNote").value.trim()||null};if(!t.profile_id){toast("profile_id là bắt buộc",!0);return}try{const{data:e}=await api("/channel-bindings","POST",t);toast("Đã tạo channel binding: "+e.id),loadChannelBindings()}catch(e){toast("Lỗi: "+(e.detail?.hint||e.message),!0)}}async function deleteChannelBinding(t){if(confirm("Xác nhận xóa channel binding "+t+"?"))try{await api("/channel-bindings/"+t,"DELETE",{}),toast("Đã xóa channel binding "+t),loadChannelBindings()}catch(e){toast("Lỗi: "+e.message,!0)}}async function loadAuditLog(){const t=document.getElementById("auditTypeFilter").value,e=t?`?policy_type=${encodeURIComponent(t)}`:"";try{const{data:n}=await api("/audit-log"+e),o=document.getElementById("auditBody");if(!n.items.length){o.innerHTML='<tr><td colspan="7" class="empty">Không có log nào.</td></tr>';return}o.innerHTML=n.items.map(a=>`
      <tr>
        <td style="font-size:.78rem">${a.created_at}</td>
        <td>${a.policy_type}</td>
        <td style="font-family:monospace;font-size:.78rem">${a.policy_id}</td>
        <td><strong>${a.action}</strong></td>
        <td>${a.changed_by}</td>
        <td>${a.policy_revision}</td>
        <td>${a.requires_approval?'<span class="badge-deny">T2</span>':""}</td>
      </tr>`).join("")}catch(n){toast("Lỗi tải audit log: "+n.message,!0)}}window.addEventListener("DOMContentLoaded",()=>{loadToolPolicies()});
