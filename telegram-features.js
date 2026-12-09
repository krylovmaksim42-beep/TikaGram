/* TikaGram: Telegram-like replies, cloud edits and delete-for-everyone */
(() => {
  const $ = id => document.getElementById(id);
  let reply = null, editing = null, pendingReply = null, context = null;
  const getBox = (x, mid) => x.log.querySelector('[data-mid="'+CSS.escape(mid)+'"]');
  function contextBar(){
    if(!context){
      context=document.createElement('div');context.id='tg-compose-context';
      context.innerHTML='<div><b></b><small></small></div><button type="button">×</button>';
      $('bar').insertAdjacentElement('beforebegin',context);
      context.querySelector('button').onclick=()=>{reply=null;editing=null;contextBar();};
    }
    const active=editing||reply;context.hidden=!active;
    if(active){context.querySelector('b').textContent=editing?'Редактирование':'Ответ на сообщение';context.querySelector('small').textContent=active.text.slice(0,110);}
  }
  function style(){
    if(document.getElementById('tg-feature-style'))return;
    const s=document.createElement('style');s.id='tg-feature-style';
    s.textContent='#tg-compose-context{display:flex;align-items:center;gap:12px;padding:8px 14px;background:var(--glass);backdrop-filter:blur(24px);border-top:1px solid #ffffff22}#tg-compose-context[hidden]{display:none}#tg-compose-context>div{flex:1;min-width:0;display:grid}#tg-compose-context b{font-size:12px;color:var(--accent)}#tg-compose-context small{font-size:12px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}#tg-compose-context button{width:32px;height:32px;border-radius:50%;background:var(--card);color:var(--fg);font-size:20px}.reply-quote{padding:5px 9px;margin-bottom:6px;border-left:3px solid var(--accent);border-radius:7px;background:color-mix(in srgb,var(--accent) 12%,transparent);font-size:12px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}.edited-label{display:block;text-align:right;font-size:10px;color:var(--muted);margin-top:2px}';
    document.head.append(s);
  }
  style();
  const oldSend=window.send;
  if(typeof oldSend==='function'){
    window.send=function(d,u){
      if(editing){
        const x=window.chats?.get(u||window.cur), target=editing.mid, node=x&&getBox(x,target), cloudId=node?.dataset.cloudId||(target.startsWith('cloud-')?target.slice(6):'');
        const text=String(d.text||'').trim();
        if(!text)return false;
        if(!cloudId||!window.sb||!window.me?.authId){alert('Изменение доступно для сообщений, сохранённых в облаке.');return false;}
        window.sb.from('messages').update({body:{type:'text',text},edited_at:new Date().toISOString()}).eq('id',cloudId).eq('sender_id',window.me.authId).then(({error})=>{
          if(error){alert('Не удалось изменить сообщение: '+error.message);return;}
          if(node){node.dataset.body=text;const c=node.querySelector('.message-text');if(c)c.textContent=text;let tag=node.querySelector('.edited-label');if(!tag){tag=document.createElement('small');tag.className='edited-label';tag.textContent='изменено';node.append(tag);}}
        });
        editing=null;contextBar();return true;
      }
      if(reply){d={...d,replyTo:reply.mid,replyText:reply.text};pendingReply=reply;}
      const result=oldSend(d,u);
      pendingReply=null;reply=null;contextBar();
      return result;
    };
  }
  const oldCloudSend=window.cloudSendText;
  if(typeof oldCloudSend==='function'){
    window.cloudSendText=async function(u,text){
      if(!pendingReply)return oldCloudSend(u,text);
      let cid=window.cloudConversations.get(u);
      if(!cid){const {data,error}=await window.sb.rpc('create_direct_conversation',{peer_username:u});if(error)throw error;cid=data;window.cloudConversations.set(u,cid);}
      const {data,error}=await window.sb.from('messages').insert({conversation_id:cid,sender_id:window.me.authId,body:{type:'text',text:String(text).slice(0,10000),replyTo:pendingReply.mid,replyText:pendingReply.text}}).select('id').single();
      if(error)throw error;
      const x=window.chats.get(u),last=x&&x.log.querySelector('.m.mine:last-of-type');
      if(last)last.dataset.cloudId=data.id;
      if(x)for(const t of x.log.querySelectorAll('[data-wait]')){t.textContent=t.textContent.replace('🕓','✓');delete t.dataset.wait;}
      return data.id;
    };
  }
  const oldMenu=window.openMsgMenu;
  if(typeof oldMenu==='function'){
    window.openMsgMenu=function(x,mid,mine){
      oldMenu(x,mid,mine);
      const box=getBox(x,mid), sheet=$('sheet');
      if(!box||!sheet)return;
      const add=(label,fn)=>{const b=document.createElement('button');b.type='button';b.textContent=label;b.style.cssText='width:100%;padding:13px;border-radius:18px;background:var(--card);color:var(--fg);font-weight:700';b.onclick=fn;sheet.insertBefore(b,sheet.children[1]||null);};
      const text=box.dataset.body||box.querySelector('.message-text')?.textContent||'';
      add('↩ Ответить',()=>{reply={mid,text:text||box.dataset.preview||'Сообщение'};editing=null;contextBar();$('text').focus();window.closeSheet();});
      if(mine&&text){
        add('✏️ Изменить',()=>{editing={mid,text};reply=null;contextBar();$('text').value=text;$('text').focus();$('text').dispatchEvent(new Event('input',{bubbles:true}));window.closeSheet();});
      }
      if(mine){
        const del=[...sheet.querySelectorAll('button')].find(b=>b.textContent.includes('Удалить у всех'));
        if(del)del.onclick=async()=>{
          const cloudId=box.dataset.cloudId||(mid.startsWith('cloud-')?mid.slice(6):'');
          if(cloudId&&window.sb&&window.me?.authId){
            const {error}=await window.sb.from('messages').update({deleted_at:new Date().toISOString()}).eq('id',cloudId).eq('sender_id',window.me.authId);
            if(error){alert('Не удалось удалить: '+error.message);return;}
          }
          if(x.conn&&x.conn.open)x.conn.send({type:'del',mid});
          window.removeMsgDom(x,mid);window.removeMsgDb(mid);window.closeSheet();
        };
      }
    };
  }
  // Existing messages receive cloud ids from their stable cloud-* DOM id.
  document.querySelectorAll('.m[data-mid^="cloud-"]').forEach(n=>n.dataset.cloudId=n.dataset.mid.slice(6));
})();
