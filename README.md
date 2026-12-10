# RS Toolkit - Futebol Ragdoll (Ragdoll Soccer)

Script Luau de arquivo unico para o Delta (mobile). **Nada aqui foi testado dentro do jogo.**

## Carregar

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/Ramos243/ragdoll-soccer-toolkit/main/RagdollSoccer_Toolkit.lua"))()
```

O raw do GitHub pode demorar alguns minutos para refletir uma atualizacao.

## O que faz

- **Scan do jogo**: mede bola, gols, remotes, times, NPCs, Humanoid e a seta `SCORE HERE`.
- **Espiar remotes**: registra o que o jogo envia ao servidor no chute (segure e solte), lob, carrinho e passe.
- **Copiar log**: copia (ou salva em arquivo) tudo para voce colar de volta.
- **ESP**: bola (com distancia), jogadores (verde/vermelho/amarelo), NPCs (goleiros?) e gols candidatos.
- **HUD de mira**: ponto da bola prevista, linha bola -> gol e aviso `CHUTA!`.
- **Perseguir / Defender / Atacar**: movimento assistido; o joystick tem prioridade.
- **Velocidade**: multiplica o WalkSpeed definido pelo jogo (o servidor pode anular).

## O que NAO existe ainda

Chute, lob, carrinho e passe automaticos. Dependem do remote real do jogo, que so o
`Espiar remotes` revela. Rode Scan, ligue o spy, faca as acoes, copie o log e use-o para escrever essa parte.

## Premissas (nao medidas)

Nomes de bola/gol, tamanhos, distancias, angulos e multiplicadores estao em `CONFIG` no topo do arquivo, marcados como premissa ou nao calibrado.
Para forcar o caminho da bola, execute antes do loadstring:

```lua
getgenv().RS_CONFIG = { BallPath = "Workspace.NomeDaBola" }
```

## Limites conhecidos

- O spy so captura `FireServer`/`InvokeServer` chamados com `:`; o hook continua instalado (inerte) depois de Descarregar.
- Perseguir/Defender/Atacar assumem movimento por Humanoid.
- `SCORE HERE` e uma heuristica baseada em um guia; confirme com o Scan.

## Verificacao feita

Compila com Luau 0.749; 56 checagens da logica pura passam; teste de carga em ambiente Roblox simulado passa. Nenhum teste no jogo real.
