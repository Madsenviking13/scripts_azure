import pyarrow.parquet as pq
import pyarrow as pa
import glob
import os

# Pasta onde estão os arquivos parquet
input_dir = r".\diretorio_origem\"
output_file = r".\diretorio_destino\arquivo.parquet"

# Lista todos os arquivos .parquet da pasta
parquet_files = glob.glob(os.path.join(input_dir, "*.parquet"))

if not parquet_files:
    raise RuntimeError("Nenhum arquivo parquet encontrado na pasta especificada.")

# Cria o writer apenas depois de saber o schema do primeiro arquivo
writer = None
batch_size = 100_000  # número de linhas por lote (ajuste conforme necessário)

for file_path in parquet_files:
    print(f"Processando arquivo: {file_path}")
    parquet_file = pq.ParquetFile(file_path)

    for batch in parquet_file.iter_batches(batch_size=batch_size):
        if writer is None:
            # Cria o writer com o schema do primeiro batch
            writer = pq.ParquetWriter(output_file, batch.schema)
        writer.write_batch(batch)

# Fecha o writer após processar tudo
if writer:
    writer.close()
    print(f"Arquivo combinado salvo em: {output_file}")
else:
    print("Nenhum dado foi processado.")
