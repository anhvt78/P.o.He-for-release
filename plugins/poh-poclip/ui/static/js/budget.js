let _stopPolicyId=null;const NOW_ISO=new Date().toISOString().slice(0,10),MONTH_START=NOW_ISO.slice(0,7)+"-01";async function loadAll(){document.getElementById("bv-status").textContent="Đang tải...",await Promise.all([loadPolicies(),loadRoas()]),document.getElementById("bv-status").textContent="Cập nhật: "+new Date().toLocaleTimeString("vi-VN")}async function loadPolicies(){const t=document.getElementById("bv-policies-grid");try{const s=await(await fetch("/api/v1/budget/policies")).json();if(!s.length){t.innerHTML='<div class="bv-empty">Chưa có budget policy nào.</div>';return}const e=await Promise.all(s.map(a=>buildPolicyCard(a)));t.innerHTML=e.join("")}catch(n){t.innerHTML=`<div class="bv-empty" style="color:#ef4444;">Lỗi tải policies: ${n.message}</div>`}}async function buildPolicyCard(t){let n=0,s=0,e="green";try{const c=t.scope_id?`&scope_id=${encodeURIComponent(t.scope_id)}`:"",o=await fetch(`/api/v1/budget/status?scope_type=${t.scope_type}${c}&window=${t.window}`);if(o.ok){const i=await o.json();n=i.spent_usd,s=i.used_pct,e=i.alert_level}}catch{}let a="";try{const c=t.scope_id?`&scope_id=${encodeURIComponent(t.scope_id)}`:"",o=await fetch(`/api/v1/budget/burn-rate?scope_type=${t.scope_type}${c}&days=7`);if(o.status===422)a='<div class="bv-burn-rate">Burn rate: chưa đủ dữ liệu (cần >=3 ngày)</div>';else if(o.ok){const i=await o.json(),u=i.days_until_limit!==null?`, còn ~${i.days_until_limit.toFixed(1)} ngày`:"";a=`<div class="bv-burn-rate">Burn 7d: ${i.avg_daily_usd.toFixed(2)}/ngày, trend ${i.trend}${u}</div>`}}catch{}const d=e==="critical"?"bar-critical":e==="warning"?"bar-warning":"bar-green",r="alert-"+e,p=e==="critical"?"🔴":e==="warning"?"🟡":"🟢",v=e==="critical"?"Vượt hạn mức":e==="warning"?"Cảnh báo":"Bình thường",l=t.emergency_stop_active;return`
<div class="bv-card">
  <div class="bv-card-title">
    <span class="bv-scope-badge scope-${t.scope_type}">${t.scope_type}</span>
    ${t.scope_id||"(company-wide)"}
  </div>
  <div class="bv-stat"><span class="bv-stat-label">Hạn mức</span><span class="bv-stat-val">$${t.amount_usd.toFixed(2)}</span></div>
  <div class="bv-stat"><span class="bv-stat-label">Đã dùng</span><span class="bv-stat-val">$${n.toFixed(2)} (${s.toFixed(1)}%)</span></div>
  <div class="bv-stat"><span class="bv-stat-label">Chu kỳ</span><span class="bv-stat-val">${t.window}</span></div>
  ${a}
  <div class="bv-bar-wrap"><div class="bv-bar ${d}" style="width:${Math.min(s,100).toFixed(1)}%"></div></div>
  <div>
    <span class="bv-alert-badge ${r}">${p} ${v}</span>
    ${l?'<span class="bv-alert-badge alert-critical" style="margin-left:0.5rem;">🚨 Emergency Stop ACTIVE</span>':""}
  </div>
  ${l?"":`<button class="bv-stop-btn" onclick="openStopModal('${t.id}','${t.scope_id||t.scope_type}')">🛑 Emergency Stop</button>`}
</div>`}async function loadRoas(){const t=document.getElementById("bv-roas-list"),n=new Date().toISOString().slice(0,10)+"T23:59:59Z";try{const e=await(await fetch(`/api/v1/budget/roas?period_start=${MONTH_START}T00:00:00Z&period_end=${n}`)).json();if(!e.length){t.innerHTML='<div class="bv-empty">Chưa có dữ liệu ROAS tháng này.</div>';return}t.innerHTML=e.map(a=>`
<div class="bv-roas-row">
  <span class="bv-cluster-name">${a.cluster}</span>
  <span>Chi phí: $${a.cost_usd.toFixed(2)}</span>
  <span>Doanh thu: ${a.revenue_usd!==null?"$"+a.revenue_usd.toFixed(2):'<span style="color:#94a3b8">—</span>'}</span>
  <span class="bv-roas-val ${a.roas!==null?"roas-good":"roas-null"}">
    ROAS: ${a.roas!==null?a.roas.toFixed(2)+"x":"N/A"}
  </span>
</div>`).join("")}catch(s){t.innerHTML=`<div class="bv-empty" style="color:#ef4444;">Lỗi tải ROAS: ${s.message}</div>`}}function openStopModal(t,n){_stopPolicyId=t,document.getElementById("stop-policy-label").textContent=n+" ("+t.slice(0,8)+"...)",document.getElementById("stop-reason").value="",document.getElementById("stop-modal").classList.add("open")}function closeStopModal(){_stopPolicyId=null,document.getElementById("stop-modal").classList.remove("open")}async function confirmStop(){const t=document.getElementById("stop-actor").value.trim(),n=document.getElementById("stop-reason").value.trim();if(!n){alert("Vui lòng nhập lý do.");return}try{const s=await fetch("/api/v1/budget/emergency-stop",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({policy_id:_stopPolicyId,reason:n,actor:t})}),e=await s.json();if(!s.ok){alert("Lỗi: "+(e.detail?.error||JSON.stringify(e.detail)));return}closeStopModal(),await loadAll()}catch(s){alert("Lỗi kết nối: "+s.message)}}document.addEventListener("DOMContentLoaded",loadAll);
