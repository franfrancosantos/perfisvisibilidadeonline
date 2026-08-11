# Agregação visibilidade online
Códigos de extração e agregação de dados de pesquisadores e suas pubicações na OpenAlex. A coleta foi realizada nos dumps de bancos de dados disponibilizados pelo Center for Science and Technology Studies (CWTS), da Universidade de Leiden.

As tabelas geradas relacionam os pesquisadores, suas publicações e a atenção online recebida.

Identifica todos os pesquisadores com um Orcid válido na OpenAlex.
Coleta as informações de país, área, primeiro e último ano de publicação por pesquisador.
Identifica todos os DOIs relacionados aos ORCIDs.
Consulta as menções feitas à estes DOIs no banco de dados da Altmetric e o número de leitores no banco de dados do Mendeley.
Agrega as informações de produção (total de DOIS, total de citações e total de publicações com menção) e de atenção online por pesquisador.

Realiza uma amostra estratificada por área e gera uma tabela com as informações 786.968 pesquisadores.
Coleta os 19.658.734 relacionados aos pesquisadores e consulta os bancos da Altmetric e Mendeley para coletar as menções e número de leitores por DOI.
Por fim, agrega todas as informações e uma únicca tabela relacional que apresenta o ORCID e todas as suas métricas de produção e atenção online.
