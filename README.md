# RS Toolkit - Futebol Ragdoll (Ragdoll Soccer)

Scripts Luau para o Delta (mobile). **Nada foi testado dentro do jogo.**

## Carregar tudo (uma linha)

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/Ramos243/ragdoll-soccer-toolkit/main/RagdollSoccer_Loader.lua"))()
```

O raw do GitHub pode levar alguns minutos para refletir uma atualizacao. Cada modulo tambem carrega sozinho
(`RagdollSoccer_Toolkit.lua`, `RagdollSoccer_Actions.lua`; o `RagdollSoccer_Keeper.lua` precisa do Actions antes).

## Modulos

- **RS Toolkit**: Scan do jogo, espiar remotes, ESP (bola, jogadores, NPCs, gols), HUD de mira, Perseguir/Defender/Atacar, velocidade.
- **RS Actions**: auto DRIBLE e auto TACKLE (poke + carrinho). Nao mexe no movimento nem na camera: so dispara a acao.
- **RS Keeper**: auto SAVE (mergulho) e auto SAIDA (smother) para o goleiro. Usa a janela do RS Actions.

## Como o disparo funciona (importante)

As fontes publicas **discordam das teclas** (Q/X/E/F/G variam), entao nenhuma tecla e fixa. Em cada modulo voce toca
**"Aprender: X"** e, em ate 8 s, faz a acao no botao do jogo. O script registra qual botao (GuiButton) ou remote foi usado
e dispara o mesmo depois. Use "Testar acoes" (de preferencia em Practice) antes de ligar o automatico.

## Fluxo

1. Atacante/defensor: aprender DRIBLE, POKE, CARRINHO -> Testar -> ligar Auto DRIBLE / Auto TACKLE.
2. Goleiro: ficar em cima de cada poste e tocar "GK: marcar POSTE 1/2"; aprender MERGULHO ESQ/DIR (ou generico) e SMOTHER -> ligar Auto SAVE / Auto SAIDA.

## O que cada decisao faz

- **Drible**: so dispara com a bola colada em voce e um adversario com contato previsto em ate 0,4 s (nem cedo, nem depois).
- **Poke**: bola ao alcance e adversario colado.
- **Carrinho**: so no ultimo momento em que ainda alcanca (janela de 0,35 s), virado para o portador e nao por tras dele. O carrinho e calculado na direcao em que voce esta virado.
- **Save**: ajuste por minimos quadrados da posicao da bola (curva, gravidade, quique), previsao do cruzamento da linha do gol, mergulho no lado certo com antecedencia proporcional a distancia ate o canto.
- **Saida**: smother so com o portador na faixa de chute, voce entre ele e o gol, virado para ele e no ultimo momento util.

## Verificacao feita (isolada, nao no jogo)

- Compilam com Luau 0.749; teste de carga em ambiente Roblox simulado passa (Actions + Keeper juntos, descarregar limpa tudo).
- Logica de timing: 35 checagens (Actions) e 50 (Keeper), 0 falhas.
- Simulacao de 3000 chutes com fisica diferente da assumida (arrasto, curva variavel, restituicao, ruido de posicao): nos chutes
  defensaveis **sob as premissas de mergulho abaixo**, 96,5% teriam sido defendidos a tempo, 1,9% tarde, 0% lado errado, 1,7% nao detectados;
  11,9% dos chutes claramente pra fora geraram mergulho. Os parametros `DiveLatPad=1.0` e `GoalMargin=0.5` vieram dessa grade.

## Premissas NAO medidas (em CONFIG de cada arquivo)

Velocidade e alcance do mergulho, velocidade do carrinho, cooldowns, raios de contato, altura do travessao, restituicao inicial do quique.
A restituicao e medida em runtime se a bola quicar; o resto precisa de ajuste no jogo. Os numeros da simulacao dependem dessas premissas.

## Limites conhecidos

- O spy so captura `FireServer`/`InvokeServer` chamados com `:`; o hook continua instalado (inerte) depois de descarregar.
- Disparo por botao usa `getconnections`/`firesignal` (se o executor tiver); handlers por `InputBegan` podem nao responder.
- Replay de remote usa os mesmos argumentos capturados; se o jogo valida direcao/tempo, pode ser ignorado.
- Dispararia "mergulho" para o lado errado se o jogo definir esquerda/direita pela camera e nao pelo personagem.
- Times: usa `Player.Team` ou atributos `Team/TeamName/team/Side`; se nao achar, o auto TACKLE nao age (ha opcao de assumir adversario).
