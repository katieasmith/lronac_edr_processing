# > pds2isis from=sldem2015_512_XXn_XXn_XXX_XXX_float.LBL to=SLDEM2015_512_XXn_XXn_XXX_XXX.cub

# ^ Repeat the above command for each tile, and list all the cube paths in sldem.lis

# > automos fromlist=sldem.lis mosaic=SLDEM_km.cub matchbandbin=false

# > fx f1=SLDEM_km.cub to=SLDEM_m_rad.cub equation="f1*1000"

# > demprep from=SLDEM_m_rad.cub to=SLDEM.demprep.cub

sldem_folder=~/SLDEM
rawdir="$sldem_folder/SLDEM_raw"
list="$sldem_folder/sldem.lis"
touch "$list"
outdir="$sldem_folder/SLDEM_cub_files"
mkdir -p "$outdir"

for f in "$rawdir"/*.LBL; do
  lblfile=$(basename "$f")
  name=${lblfile%_FLOAT.LBL}

  if pds2isis from="$f" to="$outdir/$name.cub"; then
    echo "$outdir/$name.cub" >> "$list"
    echo "[PROCESSED] $name"
  else
    echo "[FAIL] $name"
  fi

done

echo "PDS files converted to cube files"
echo "sldem.lis created"

automos fromlist="$sldem_folder/sldem.lis" mosaic=SLDEM_km.cub matchbandbin=no

echo "SLDEM_km.cub created"

fx f1=SLDEM_km.cub to=SLDEM_m_rad.cub equation="f1*1000"

echo "SLDEM_m_rad.cub created"

demprep from=SLDEM_m_rad.cub to=SLDEM.demprep.cub

echo "SLDEM.demprep.cub created"
echo "[end]"