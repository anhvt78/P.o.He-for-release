async function loadTree(){const e=document.getElementById("oc-tree-wrap"),n=document.getElementById("oc-status");e.innerHTML='<div class="oc-empty"><span class="spinner"></span> Đang tải sơ đồ tổ chức...</div>',n.textContent="";try{const s=await fetch("/api/v1/org/tree"),a=await s.json();if(!s.ok){e.innerHTML=`<div class="oc-empty" style="color:#ef4444;">Lỗi: ${a.detail?.error||"Không tải được"}</div>`;return}!a.tree||a.tree.length===0?e.innerHTML=`
        <div class="oc-empty">Chưa có dữ liệu tổ chức.</div>
        <div class="oc-empty-hint">Chạy POST /api/v1/org/sync để đồng bộ từ role cards.</div>
      `:(e.innerHTML="",a.tree.forEach(o=>e.appendChild(buildNode(o)))),renderVetoSection(a.veto_relationships||[]);const t=a.heartbeat_summary||{};n.textContent=`Tổng: ${t.total||0} | 🟢 ${t.thức||0} | ⚫ ${t.ngủ||0} | 🔴 ${t.stale||0}`}catch(s){e.innerHTML=`<div class="oc-empty" style="color:#ef4444;">Lỗi kết nối: ${escHtml(s.message)}</div>`}}function buildNode(e){const n=document.createElement("div");n.className="oc-node";const s=e.heartbeat_status||"ngủ";let a,t;s==="thức"?(a="🟢",t="hb-thuc"):s==="stale"?(a="🔴",t="hb-stale"):(a="⚫",t="hb-ngu");const o=e.running_task_count||0,i=e.org_unit?`<span class="oc-unit">${escHtml(e.org_unit)}</span>`:"";if(n.innerHTML=`
    <div class="oc-node-header" onclick="openDetailModal('${escHtml(e.profile_id)}')">
      <span class="oc-profile-id">${escHtml(e.profile_id)}</span>
      <span class="oc-role">${escHtml(e.role||"")}</span>
      ${i}
      <span class="oc-hb-badge ${t}">${a} ${s}</span>
      <span class="oc-task-count">${o>0?`📋 ${o} task`:""}</span>
    </div>
    <div class="oc-children" id="oc-children-${escHtml(e.profile_id)}" style="display:block;"></div>
  `,e.children&&e.children.length>0){const l=n.querySelector(`#oc-children-${CSS.escape(e.profile_id)}`);e.children.forEach(c=>l.appendChild(buildNode(c)))}return n}function renderVetoSection(e){const n=document.getElementById("oc-veto-section"),s=document.getElementById("oc-veto-list");if(!e||e.length===0){n.style.display="none";return}n.style.display="block",s.innerHTML=e.map(a=>{const t=(a.target_clusters||[]).map(o=>`<span class="oc-veto-cluster-tag">${escHtml(o)}</span>`).join("");return`
      <div class="oc-veto-row">
        <span class="oc-veto-from">${escHtml(a.from_profile)}</span>
        <span class="oc-veto-type">${escHtml(a.veto_type)}</span>
        <span class="oc-veto-arrow">⇢</span>
        <div class="oc-veto-clusters">${t}</div>
      </div>
    `}).join("")}async function openDetailModal(e){const n=document.getElementById("modal-overlay"),s=document.getElementById("modal-body"),a=document.getElementById("modal-title");a.textContent=e,s.innerHTML='<span class="spinner"></span> Đang tải...',n.classList.add("open");try{const t=await fetch(`/api/v1/org/agents/${encodeURIComponent(e)}`),o=await t.json();if(!t.ok){s.innerHTML=`<div style="color:#ef4444;">Lỗi ${t.status}: ${o.detail?.error||"Không tải được"}</div>`;return}s.innerHTML=renderAgentDetail(o)}catch(t){s.innerHTML=`<div style="color:#ef4444;">Lỗi kết nối: ${escHtml(t.message)}</div>`}}function renderAgentDetail(e){const n=e.profile||{},s=n.heartbeat_status||"ngủ";let a=s==="thức"?"🟢":s==="stale"?"🔴":"⚫",t=`
    <div class="modal-section-title">Thông Tin Profile</div>
    ${field("Profile ID",n.profile_id)}
    ${field("Vai trò",n.role)}
    ${field("Đơn vị (Cluster)",n.org_unit||"—")}
    ${field("Manager",n.manager_id||"(root)")}
    ${field("Heartbeat",`${a} ${s}`)}
    ${field("Lần cuối ping",n.last_heartbeat_at||"—")}
    ${field("Hoạt động",n.active?"Có":"Không")}
  `;const o=e.budget_status;o?(t+='<div class="modal-section-title">Ngân Sách</div>',t+=field("Mức cảnh báo",alertBadge(o.alert_level)),t+=field("Đã dùng (%)",o.used_pct!=null?`${o.used_pct.toFixed(1)}%`:"—"),t+=field("Còn lại (USD)",o.remaining_usd!=null?`$${o.remaining_usd.toFixed(2)}`:"—")):(t+='<div class="modal-section-title">Ngân Sách</div>',t+='<div style="font-size:0.82rem;color:#94a3b8;">Không có chính sách ngân sách.</div>');const i=e.running_tasks||[];t+=`<div class="modal-section-title">Task Đang Chạy (${i.length})</div>`,i.length===0?t+='<div style="font-size:0.82rem;color:#94a3b8;">Không có task đang chạy.</div>':t+=i.map(c=>`<div style="font-size:0.82rem;padding:0.3rem 0;border-bottom:1px solid #f1f5f9;">
        <span style="font-family:monospace;color:#475569;">${escHtml(c.task_id)}</span>
        <span style="color:#64748b;margin-left:0.5rem;">${escHtml(c.work_type||"")}</span>
        ${c.deadline?`<span style="color:#dc2626;margin-left:0.5rem;font-size:0.72rem;">⏰ ${escHtml(c.deadline)}</span>`:""}
      </div>`).join("");const l=e.policy_summary;return l&&(t+='<div class="modal-section-title">Tool Policy Summary</div>',t+=field("Tổng",l.total),t+=field("Allow",l.allow),t+=field("Deny",l.deny)),t}function field(e,n){return`<div class="modal-field"><span class="modal-label">${escHtml(e)}</span><span class="modal-value">${n??"—"}</span></div>`}function alertBadge(e){return e?`<span class="${e==="ok"?"alert-ok":e==="warning"?"alert-warn":"alert-critical"}">${escHtml(e)}</span>`:"—"}function closeModal(e){e.target===document.getElementById("modal-overlay")&&document.getElementById("modal-overlay").classList.remove("open")}function escHtml(e){return e==null?"":String(e).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;")}
