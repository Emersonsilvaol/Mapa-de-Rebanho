-- Confirma o grupo selecionado preservando validações, backup e auditoria.
CREATE OR REPLACE FUNCTION mapa_private.conciliar_irancho_grupo(p_payload jsonb, p_revision bigint, p_itens jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET work_mem TO '16MB'
AS $function$
declare e public.mapa_rebanho_estado%rowtype; c public.mapa_irancho_posicoes%rowtype; l public.mapa_locais_setores%rowtype;
 t jsonb; m jsonb; a jsonb; esperado jsonb; novos jsonb:='[]'; alterados jsonb:='{}'; ids text[]:='{}'; keys text[]:='{}'; result jsonb;
 movement_ids text[]; animal_ids text[]; sisbovs text[]; movement_map jsonb; animal_map jsonb; position_counts jsonb; existing_ids jsonb; existing_keys jsonb; delta_mode boolean; animal_offsets jsonb; changed_slot record; comparison_key text;
begin
 if not mapa_private.is_owner() then raise exception 'Acesso exclusivo do proprietário.' using errcode='42501';end if;
 if jsonb_typeof(p_itens) is distinct from 'array' or jsonb_array_length(p_itens) not between 1 and 100 then raise exception 'Selecione de 1 a 100 animais.';end if;
 select * into e from public.mapa_rebanho_estado where id='principal' for update;
 if e.revision is distinct from p_revision then return jsonb_build_object('ok',false,'conflict',true,'revision',e.revision);end if;
 -- New clients send only approved movements; old clients may still send a full snapshot.
 if jsonb_typeof(p_payload->'movimentacoes') is distinct from 'array' then raise exception 'Movimentações inválidas.';end if;
 delta_mode:=not (p_payload ? 'animais');
 if delta_mode and ((p_payload-'movimentacoes')<>'{}'::jsonb or jsonb_array_length(p_payload->'movimentacoes')<>jsonb_array_length(p_itens)) then raise exception 'Envie somente as movimentações aprovadas.';end if;
 select array_agg(approval_item.value->>'mov_id') into movement_ids from jsonb_array_elements(p_itens) as approval_item(value);
 if exists(select 1 from unnest(movement_ids) id group by id having count(*)>1 or nullif(id,'') is null) then raise exception 'Movimentações ausentes ou repetidas.';end if;
 -- Each large JSON array is scanned once, rather than once per approved animal.
 select coalesce(jsonb_object_agg(v->>'id',v),'{}'::jsonb),array_agg(v->>'animalId'),array_agg(v->>'sisbov')
 into movement_map,animal_ids,sisbovs from jsonb_array_elements(p_payload->'movimentacoes') v where v->>'id'=any(movement_ids);
 if (select count(*) from jsonb_object_keys(movement_map))<>jsonb_array_length(p_itens) then raise exception 'Movimentação não encontrada.';end if;
 select coalesce(jsonb_object_agg(slot.value->>'id',slot.value),'{}'::jsonb),coalesce(jsonb_object_agg(slot.value->>'id',slot.ord-1),'{}'::jsonb) into animal_map,animal_offsets from jsonb_array_elements(e.payload->'animais') with ordinality as slot(value,ord) where slot.value->>'id'=any(animal_ids);
 select coalesce(jsonb_object_agg(counts.sisbov,counts.n),'{}'::jsonb) into position_counts
 from (select p.sisbov,count(*) n from public.mapa_irancho_posicoes p where p.sisbov=any(sisbovs) and coalesce((p.payload->>'ativo')::boolean,false) group by p.sisbov) counts;
 select coalesce(jsonb_object_agg(v->>'id',true),'{}'::jsonb),coalesce(jsonb_object_agg(v->>'iranchoPosicaoChave',true) filter(where nullif(v->>'iranchoPosicaoChave','') is not null),'{}'::jsonb)
 into existing_ids,existing_keys from jsonb_array_elements(e.payload->'movimentacoes') v;

 for t in select value from jsonb_array_elements(p_itens) loop
  select * into c from public.mapa_irancho_posicoes where id_animal=(t->>'id_irancho')::uuid for share;
  if not found or c.verificado_em is null or c.verificado_em<now()-interval '2 minutes' or c.payload is distinct from t->'posicao' or not coalesce((c.payload->>'ativo')::boolean,false) then raise exception 'A posição no iRancho mudou ou venceu. Refaça a conferência.';end if;
  if c.sisbov !~ '^[0-9]{15}$' or nullif(c.payload->>'lote','') is null or nullif(c.payload->>'secao_gestao','') is null then raise exception 'Posição incompleta no iRancho.';end if;
  if coalesce((position_counts->>c.sisbov)::integer,0)=0 then raise exception 'SISBOV indisponível.';end if;
  if (position_counts->>c.sisbov)::integer>1 then raise exception 'SISBOV repetido no iRancho.';end if;
  select * into l from public.mapa_locais_setores where id=(t->>'local_id')::uuid and ativo for share;
  if not found or upper(btrim(l.local)) is distinct from upper(btrim(c.payload->>'local')) or l.secao is distinct from c.payload->>'secao_gestao' or t->'depois' is distinct from jsonb_build_object('setor',l.secao,'local',l.local,'lote',c.payload->>'lote') then raise exception 'O vínculo local, setor ou lote mudou.';end if;
  m:=movement_map->(t->>'mov_id');
  a:=animal_map->(m->>'animalId');
  if m is null or a is null or m->'iranchoPosicao' is distinct from c.payload or m->>'sisbov' is distinct from c.sisbov or m->>'autorizadoPor' is distinct from auth.uid()::text or (m->>'quantidade')::numeric is distinct from 1 or m->>'tipo' not in ('Transferência entre Seções','Movimentação entre Locais') or m->>'local' is distinct from l.local or m->>'lote' is distinct from c.payload->>'lote' or m->>'data' is distinct from (now() at time zone 'America/Campo_Grande')::date::text or nullif(m->>'iranchoPosicaoChave','') is null then raise exception 'Movimentação inválida.';end if;
  if m->>'setorOrigem' is distinct from t->'antes'->>'setor' or m->>'localOrigem' is distinct from t->'antes'->>'local' or (case when m->>'tipo'='Transferência entre Seções' then m->>'setorDestino' else m->>'setorOrigem' end) is distinct from l.secao then raise exception 'Origem ou destino inválido.';end if;
  if m->>'animalId'=any(ids) or m->>'iranchoPosicaoChave'=any(keys) or existing_keys ? (m->>'iranchoPosicaoChave') or existing_ids ? (m->>'id') then raise exception 'Animal ou posição já aplicada.';end if;
  ids:=array_append(ids,m->>'animalId');keys:=array_append(keys,m->>'iranchoPosicaoChave');novos:=novos||jsonb_build_array(m);alterados:=alterados||jsonb_build_object(m->>'animalId',c.payload->>'lote');
 end loop;
 select jsonb_agg(case when alterados ? (animal_row.value->>'id') then jsonb_set(animal_row.value,'{loteAtual}',alterados->(animal_row.value->>'id')) else animal_row.value end) into a from jsonb_array_elements(e.payload->'animais') as animal_row(value);
 esperado:=e.payload||jsonb_build_object('animais',a,'movimentacoes',(e.payload->'movimentacoes')||novos);
 if not delta_mode then
 for comparison_key in select jsonb_object_keys(esperado) union select jsonb_object_keys(p_payload) loop
  if comparison_key='geradoEm' then continue;end if;
  if comparison_key='config' then
   if ((esperado->comparison_key)-'_centralUpdatedAt') is distinct from ((p_payload->comparison_key)-'_centralUpdatedAt') then raise exception 'O grupo contém alterações fora das posições aprovadas.';end if;
  elsif (esperado->comparison_key) is distinct from (p_payload->comparison_key) then raise exception 'O grupo contém alterações fora das posições aprovadas.';end if;
 end loop;
 end if;
 -- O grupo já validou cada ID, a revisão e todos os campos permitidos.
 -- A gravação mantém os gatilhos de validação, backup, revisão e auditoria.
 -- Não repete a deduplicação geral de cadastros que este fluxo não altera.
 perform set_config('mapa.motivo','Conferência iRancho — '||jsonb_array_length(p_itens)||' animais',true);
 update public.mapa_rebanho_estado
 set payload=jsonb_set(esperado,'{geradoEm}',to_jsonb(now())),updated_by=auth.uid()
 where id='principal' and revision=p_revision
 returning jsonb_build_object('ok',true,'revision',revision,'updated_at',updated_at,'deduplicated_groups',0) into result;
 if not coalesce((result->>'ok')::boolean,false) then return result;end if;
 for t in select value from jsonb_array_elements(p_itens) loop
  insert into public.mapa_conciliacao_local(sisbov,local,lote,secao_mapa,secao_local,status,source_timestamp,decided_by,decided_at,updated_at,detalhes)
  values(t->'posicao'->>'sisbov',t->'depois'->>'local',t->'depois'->>'lote',t->'antes'->>'setor',t->'depois'->>'setor','resolvido',now(),auth.uid(),now(),now(),jsonb_build_object('fonte','iRancho — posição atual revalidada','antes',t->'antes','depois',t->'depois','posicao',t->'posicao','movimentacaoId',t->>'mov_id','usuario',auth.uid()));
 end loop;
 return result;
end $function$
;

alter function public.mapa_conciliar_irancho_grupo(jsonb,bigint,jsonb) set statement_timeout='30s'; notify pgrst,'reload schema';
