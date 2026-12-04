const {test}=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../index.html'),'utf8');
const start=html.indexOf('async function confirmarAprovacaoIrancho(');
const source=html.slice(start,html.indexOf('async function consultarLocaisIrancho(',start));
function ambiente(){
 const messages=[],calls=[],button={textContent:'Confirmar posição',disabled:false,isConnected:true},status={};
 const animal={id:'a1',sisbov:'105500381856944',status:'ATIVO',setorAtual:'Confinamento',localAtual:'D-4',loteAtual:''};
 const local={id:'l1',ativo:true,secao:'Tope',local:'1311'};
 const posicao={id_animal:'i1',sisbov:animal.sisbov,lote:'GM5'};
 const plano=[{x:{posicao,localCadastro:local},antes:{setor:'Confinamento',local:'D-4',lote:''},depois:{setor:'Tope',local:'1311',lote:'GM5'}}];
 const ctx={IRANCHO_OCUPADO:false,CONCILIACAO_OCUPADA:false,LOCAL_DIRTY:false,CONFLITO_CENTRAL:false,_syncEmAndamento:false,
  CENTRAL_REVISION:9,DB_GENERATION:2,AUTH_USER:{id:'owner'},DB:{animais:[{...animal}],movimentacoes:[],setores:['Tope'],config:{}},
  document:{getElementById:id=>id==='irConfirmarPosicao'?button:status},verificarAcessoAtual:async()=>true,exigirAdmin:()=>true,
  invocarPosicoesIrancho:async()=>{},carregarLocaisSetores:async()=>[local],indiceAnimaisGestao:()=>new Map([[animal.sisbov,animal]]),
  buildMapaUICached:()=>[],todayISO:()=> '2026-12-04',normalizarSisbov:String,structuredClone,Intl,Date,
  chavePosicaoIrancho:()=> 'key',uid:()=> 'm1',analisarLoteMov:()=>({erros:[]}),
  authClient:{rpc:async(name,args)=>{calls.push({name,args});return {data:{ok:true,revision:10},error:null};}},
  idbSet:async()=>{},LS_KEYS:{mov:'mov',animais:'animais'},invalidarMapaUICache(){},atualizarEstadoProtecao(){},
  closeModal(){ctx.closed=true;},IRANCHO_SELECAO:new Set(),lerPosicoesGestao:async()=>[],montarControleIrancho(){},
  renderControleIrancho(){},renderHeaderCounters(){},toast:m=>messages.push(m),clearTimeout(){},_syncTimer:null,
  mostrarConflitoCentral(){ctx.conflictShown=true;},buscarBaseAutorizada:async()=>({revision:9,payload:ctx.DB})};
 vm.createContext(ctx);vm.runInContext(source,ctx);
 return {ctx,plano,calls,button,status,messages};
}
test('confirma somente os animais selecionados e aplica o resultado após o servidor',async()=>{
 const {ctx,plano,calls,button}=ambiente();
 await ctx.confirmarAprovacaoIrancho(plano,9,2);
 assert.equal(calls[0].name,'mapa_conciliar_irancho_grupo');
 assert.deepEqual(Object.keys(calls[0].args).sort(),['p_itens','p_payload','p_revision']);
 assert.equal(calls[0].args.p_payload.movimentacoes[0].animalId,'a1');
 assert.deepEqual(Object.keys(calls[0].args.p_payload),['movimentacoes']);
 assert.equal(ctx.DB.movimentacoes.length,1);assert.equal(ctx.CENTRAL_REVISION,10);
 assert.equal(ctx.closed,true);assert.equal(button.disabled,false);
});
test('clique duplo fica bloqueado até a confirmação terminar',async()=>{
 const {ctx,plano,calls,button}=ambiente();let release;
 ctx.invocarPosicoesIrancho=()=>new Promise(r=>release=r);
 const first=ctx.confirmarAprovacaoIrancho(plano,9,2);
 await new Promise(r=>setImmediate(r));
 assert.equal(button.disabled,true);assert.equal(button.textContent,'Confirmando…');
 await ctx.confirmarAprovacaoIrancho(plano,9,2);release();await first;
 assert.equal(calls.length,1);
});
test('falha de rede não aplica movimento local nem informa sucesso',async()=>{
 const {ctx,plano,status,messages,button}=ambiente();
 ctx.authClient.rpc=async()=>({error:{message:'TypeError: Failed to fetch'}});
 await ctx.confirmarAprovacaoIrancho(plano,9,2);
 assert.equal(ctx.DB.movimentacoes.length,0);assert.equal(ctx.closed,undefined);
 assert.match(status.textContent,/Não foi possível confirmar/);
 assert.ok(!messages.some(m=>m.includes('posições salvas')));assert.equal(button.disabled,false);
});
test('resposta perdida após gravação é reconhecida sem reenviar o grupo',async()=>{
 const {ctx,plano}=ambiente();let count=0;
 ctx.authClient.rpc=async(name,args)=>{
  count++;ctx.buscarBaseAutorizada=async()=>({revision:10,payload:{...ctx.DB,movimentacoes:args.p_payload.movimentacoes}});
  return {error:{message:'Failed to fetch'}};
 };
 await ctx.confirmarAprovacaoIrancho(plano,9,2);
 assert.equal(count,1);assert.equal(ctx.DB.movimentacoes.length,1);assert.equal(ctx.closed,true);
});
test('resultado incerto bloqueia repetição até recarregar a base',async()=>{
 const {ctx,plano,status}=ambiente();let count=0;
 ctx.authClient.rpc=async()=>{count++;return {error:{message:'Failed to fetch'}};};
 ctx.buscarBaseAutorizada=async()=>{throw Error('offline');};
 await ctx.confirmarAprovacaoIrancho(plano,9,2);
 assert.equal(ctx.CONFLITO_CENTRAL,true);assert.match(status.textContent,/verificar o salvamento/);
 await ctx.confirmarAprovacaoIrancho(plano,9,2);assert.equal(count,1);
});
test('revisão alterada não substitui a base nem aplica a posição antiga',async()=>{
 const {ctx,plano,calls}=ambiente();ctx.CENTRAL_REVISION=11;
 await ctx.confirmarAprovacaoIrancho(plano,9,2);
 assert.equal(calls.length,0);assert.equal(ctx.DB.movimentacoes.length,0);
});
