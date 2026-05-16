-- ============================================================
-- THEOVI — Migrações Fase 2 — ANA Operacional Multi-Restaurante
-- Rodar no SQL Editor do Supabase, nessa ordem exata.
-- Cada bloco está envolvido em BEGIN/COMMIT para ser atômico.
-- ============================================================


-- ============================================================
-- MIGRAÇÃO 1 — conversas
-- Problema: telefone unique impede multi-restaurante
-- Fix: unique composto (cliente_theovi_id + telefone)
--      pedido_em_aberto: boolean → jsonb
-- ============================================================
BEGIN;

-- 1.0 Pré-checagem: aborta se já existir duplicata que violaria o unique composto
DO $$
DECLARE
  v_dup integer;
BEGIN
  SELECT COUNT(*) INTO v_dup
  FROM (
    SELECT cliente_theovi_id, telefone
    FROM conversas
    WHERE cliente_theovi_id IS NOT NULL
      AND telefone IS NOT NULL
    GROUP BY cliente_theovi_id, telefone
    HAVING COUNT(*) > 1
  ) d;

  IF v_dup > 0 THEN
    RAISE EXCEPTION 'Existem % par(es) duplicado(s) de (cliente_theovi_id, telefone) em conversas. Resolva antes de aplicar o unique.', v_dup;
  END IF;
END $$;

-- 1.1 Remove constraint unique antiga no telefone (se existir)
ALTER TABLE conversas
  DROP CONSTRAINT IF EXISTS conversas_telefone_key;

-- 1.2 Troca pedido_em_aberto de boolean para jsonb
ALTER TABLE conversas
  ALTER COLUMN pedido_em_aberto DROP DEFAULT;

ALTER TABLE conversas
  ALTER COLUMN pedido_em_aberto TYPE jsonb
  USING CASE
    WHEN pedido_em_aberto = true THEN '{"status": "montando"}'::jsonb
    ELSE NULL
  END;

-- 1.3 Remove unique composto antigo (idempotência) e recria
ALTER TABLE conversas
  DROP CONSTRAINT IF EXISTS conversas_cliente_telefone_key;

ALTER TABLE conversas
  ADD CONSTRAINT conversas_cliente_telefone_key
  UNIQUE (cliente_theovi_id, telefone);

-- 1.4 Índice para busca rápida por conversa
CREATE INDEX IF NOT EXISTS idx_conversas_cliente_telefone
  ON conversas (cliente_theovi_id, telefone);

COMMIT;

-- Verificação
SELECT column_name, data_type
FROM information_schema.columns
WHERE table_name = 'conversas'
  AND column_name IN ('telefone', 'pedido_em_aberto', 'cliente_theovi_id');


-- ============================================================
-- MIGRAÇÃO 2 — pedidos
-- Adiciona colunas para auditoria de integração
-- ============================================================
BEGIN;

-- 2.1 Campos financeiros
ALTER TABLE pedidos
  ADD COLUMN IF NOT EXISTS subtotal     numeric(10,2) DEFAULT 0,
  ADD COLUMN IF NOT EXISTS taxa_entrega numeric(10,2) DEFAULT 0;

-- 2.2 Campos de integração operacional
ALTER TABLE pedidos
  ADD COLUMN IF NOT EXISTS integracao_id       uuid,
  ADD COLUMN IF NOT EXISTS destino             text,
  ADD COLUMN IF NOT EXISTS resposta_integracao jsonb,
  ADD COLUMN IF NOT EXISTS erro_integracao     text;

-- 2.3 Índices úteis
CREATE INDEX IF NOT EXISTS idx_pedidos_integracao_id ON pedidos (integracao_id);
CREATE INDEX IF NOT EXISTS idx_pedidos_status        ON pedidos (status);

COMMIT;

-- Verificação
SELECT column_name, data_type
FROM information_schema.columns
WHERE table_name = 'pedidos'
ORDER BY ordinal_position;


-- ============================================================
-- MIGRAÇÃO 3 — clientes_theovi
-- Garante evolution_instance_id com índice único
-- ============================================================
BEGIN;

-- 3.1 Garante que a coluna existe
ALTER TABLE clientes_theovi
  ADD COLUMN IF NOT EXISTS evolution_instance_id text;

-- 3.2 Pré-checagem: aborta se houver evolution_instance_id duplicado
DO $$
DECLARE
  v_dup integer;
BEGIN
  SELECT COUNT(*) INTO v_dup
  FROM (
    SELECT evolution_instance_id
    FROM clientes_theovi
    WHERE evolution_instance_id IS NOT NULL
    GROUP BY evolution_instance_id
    HAVING COUNT(*) > 1
  ) d;

  IF v_dup > 0 THEN
    RAISE EXCEPTION 'Existem % evolution_instance_id duplicado(s) em clientes_theovi. Resolva antes de aplicar o unique.', v_dup;
  END IF;
END $$;

-- 3.3 Unique para não ter dois restaurantes na mesma instância
ALTER TABLE clientes_theovi
  DROP CONSTRAINT IF EXISTS clientes_theovi_evolution_instance_id_key;

ALTER TABLE clientes_theovi
  ADD CONSTRAINT clientes_theovi_evolution_instance_id_key
  UNIQUE (evolution_instance_id);

-- 3.4 Índice parcial para busca no webhook (chamado em toda mensagem recebida)
CREATE INDEX IF NOT EXISTS idx_clientes_evolution_instance
  ON clientes_theovi (evolution_instance_id)
  WHERE ativo = true;

COMMIT;

-- Verificação
SELECT id, nome_negocio, evolution_instance_id, ativo
FROM clientes_theovi
ORDER BY nome_negocio;


-- ============================================================
-- INSERT DE TESTE — restaurante real para validar o fluxo
-- Substitua os valores pelos dados reais do seu restaurante
-- ============================================================
INSERT INTO clientes_theovi (
  nome_negocio,
  numero_whatsapp,
  evolution_instance_id,
  nome_agente,
  ativo,
  plano,
  configuracoes
)
VALUES (
  'Burger do Zé',
  '5548991792295',
  'ana-teste',
  'Ana',
  true,
  'starter',
  '{
    "horario": "Seg a Dom 11h às 23h",
    "endereco": "Rua das Flores, 123 — Centro",
    "entrega": true,
    "retirada": true,
    "taxa_entrega": 5.00,
    "tempo_entrega_min": 40,
    "tempo_retirada_min": 15,
    "formas_pagamento": ["pix", "cartao", "dinheiro"],
    "minimo_delivery": 25.00,
    "tom_de_voz": "descontraido e direto",
    "respostas_padrao": {
      "sem_informacao": "Deixa eu verificar isso com a equipe, já te respondo!",
      "fora_do_cardapio": "Esse item não temos hoje, mas posso te sugerir algo parecido?",
      "item_indisponivel": "Esse item está esgotado agora, mas temos outras opções ótimas.",
      "fora_do_horario": "Estamos fechados agora. Voltamos amanhã às 11h!"
    },
    "modo_teste": true
  }'::jsonb
)
ON CONFLICT (evolution_instance_id) DO UPDATE
  SET configuracoes = EXCLUDED.configuracoes,
      nome_negocio  = EXCLUDED.nome_negocio,
      ativo         = true;

-- Verificação final
SELECT id, nome_negocio, evolution_instance_id, ativo,
       configuracoes->>'horario'    AS horario,
       configuracoes->>'entrega'    AS entrega,
       configuracoes->>'modo_teste' AS modo_teste
FROM clientes_theovi
WHERE evolution_instance_id = 'ana-teste';
