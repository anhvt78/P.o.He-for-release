const SOURCE_ICONS={kanban:"📋",comm_log:"💬",audit_log:"🛡️"},SOURCE_LABELS={kanban:"Kanban",comm_log:"Liên lạc",audit_log:"Audit"};function fmtTs(t){if(!t)return"";try{return new Date(t).toLocaleString("vi-VN",{timeZone:"Asia/Ho_Chi_Minh"})}catch{return t}}function escHtml(t){return t?String(t).replace(/&/g,"&amp;").replace(/</g,"&lt;").replace(/>/g,"&gt;").replace(/"/g,"&quot;"):""}function setBanner(t,n){const i=document.getElementById("status-banner");i.innerHTML=t?`<div class="banner ${n}">${t}</div>`:""}function setSourcesBar(t,n){if(!t){document.getElementById("sources-bar").innerHTML="";return}const i=document.getElementById("sources-bar");i.innerHTML=`<div class="sources-bar">
    <span>Tổng: ${n} events</span>
    <span>📋 Kanban: ${t.kanban}</span>
    <span>💬 Liên lạc: ${t.comm_log}</span>
    <span>🛡️ Audit: ${t.audit_log}</span>
  </div>`}function renderTimeline(t,n){const i=document.getElementById("timeline-container");if(!t||t.length===0){i.innerHTML='<div id="empty-state">Chưa có dòng thời gian</div>';return}const s=n&&n!=="all"?t.filter(e=>e.source===n):t;if(s.length===0){i.innerHTML='<div id="empty-state">Không có events cho nguồn đã chọn</div>';return}const c=s.map(e=>{const a=`<span class="tl-badge badge-${escHtml(e.source)}">${SOURCE_ICONS[e.source]||""} ${escHtml(SOURCE_LABELS[e.source]||e.source)}</span>`,l=e.state_before||e.state_after?`
      <div class="tl-states">
        ${e.state_before?`<span class="tl-state-chip">${escHtml(e.state_before)}</span>`:""}
        ${e.state_before&&e.state_after?'<span class="tl-arrow">→</span>':""}
        ${e.state_after?`<span class="tl-state-chip">${escHtml(e.state_after)}</span>`:""}
      </div>`:"",r=e.evidence_link?`<div class="tl-evidence">🔗 <a href="${escHtml(e.evidence_link)}" target="_blank">${escHtml(e.evidence_link)}</a></div>`:"";return`
      <div class="timeline-item">
        <div class="tl-top">
          ${a}
          <span class="tl-ts">${fmtTs(e.timestamp)}</span>
          <span class="tl-actor">@${escHtml(e.actor)}</span>
        </div>
        <div class="tl-action">${escHtml(e.action)}</div>
        ${e.detail?`<div class="tl-detail">${escHtml(e.detail)}</div>`:""}
        ${r}
        ${l}
      </div>`}).join("");i.innerHTML=`<div class="timeline">${c}</div>`}let _lastData=null;function applySourceFilter(){if(!_lastData)return;const t=document.getElementById("inp-source").value;renderTimeline(_lastData.timeline,t)}document.getElementById("inp-source").addEventListener("change",applySourceFilter);async function loadTrace(){const t=document.getElementById("inp-task-id").value.trim(),n=document.getElementById("inp-corr-id").value.trim(),i=document.getElementById("inp-source").value,s=document.getElementById("inp-limit").value||200;if(setBanner("",""),setSourcesBar(null,0),document.getElementById("timeline-container").innerHTML="",_lastData=null,!t&&!n){setBanner("Cần nhập Task ID hoặc Correlation ID.","banner-err");return}const c=new URLSearchParams;t&&c.set("task_id",t),n&&c.set("correlation_id",n),c.set("limit",s),c.set("source","all"),document.getElementById("loading").style.display="block";try{const e=await fetch("/api/v1/trace?"+c.toString()),a=await e.json();if(document.getElementById("loading").style.display="none",!e.ok){const l=a.detail&&a.detail.message?a.detail.message:JSON.stringify(a.detail);setBanner("Lỗi: "+l,"banner-err");return}_lastData=a,setSourcesBar(a.sources_count,a.total_events),a.truncated&&a.message?setBanner(a.message,"banner-warn"):a.message&&setBanner(a.message,"banner-info"),renderTimeline(a.timeline,i)}catch(e){document.getElementById("loading").style.display="none",setBanner("Lỗi kết nối: "+e.message,"banner-err")}}(function(){const n=new URLSearchParams(window.location.search),i=n.get("task_id"),s=n.get("correlation_id");i&&(document.getElementById("inp-task-id").value=i),s&&(document.getElementById("inp-corr-id").value=s),(i||s)&&loadTrace()})();
