#!/bin/bash
# Full processing of LROC NAC Imagery
# Usage: ./process_edrs.sh

# Folder locations:

# Where all data is stored
datafolder=~/ProcessingEDRs

# lock folder
lockfolder="$datafolder/locks"

# Raw EDR files
imgfolder="$datafolder/img_files"

# Processed lists 
listsfolder="$datafolder/processed_lists"

# Intermediate .cub files
cubfolder="$datafolder/intermediate_cub_files"

# Extra created files
xtrafiles="$datafolder/other_files"
mosrangefolder="$xtrafiles/mosrange_files"
iakfolder="$xtrafiles/iak_files"
camptfolder="$xtrafiles/campt_files"
mapfolder="$xtrafiles/map_files"

# Exported folders
GeoTiffs="$datafolder/GeoTiffs"
catlabfolder="$datafolder/catlab_files"

# Variables
base_iak="$ISISDATA/lro/kernels/iak/lro_instrumentAddendum_v04.ti"

SLDEM_model="$datafolder/shape_models/SLDEM.demprep.cub"
GLD100_model="$datafolder/shape_models/GLD100.demprep.cub"

# Do nothing if no .IMG files are found
shopt -s nullglob

##########################################################################################################################################
# Functions for a single file
##########################################################################################################################################

# Light-time correction
# Usage: lighttimecorrection <file.raw.cub> <ShapeModel> 
lighttimecorrection() {
    local rawfile="$1"
    local ShapeModel="$2"
    local name camptfile iakfile slant_km t
    local c=299792.458      # speed of light in km/s

    name=$(basename "$rawfile" .raw.cub)
    camptfile="$camptfolder/${name}campt.txt"
    iakfile="$iakfolder/${name}.ti"

    # run initial spiceinit
    spiceinit from="$rawfile" shape=user model="$ShapeModel" spksmithed=yes >/dev/null || return 1
   
    # campt to get the slant distance
    campt from="$rawfile" to="$camptfile" append=no >/dev/null || return 1
   
    # pull slant distance in km
    slant_km=$(awk -F'=' '/SlantDistance/ {split($2, a, " "); print a[1]; exit}' "$camptfile")

    if [[ -z "$slant_km" ]]; then
        echo "Error: SlantDistance not found in $camptfile" >&2
        return 1
    fi

    # t = - d / c (s)
    t=$(awk -v d="$slant_km" -v c="$c" 'BEGIN {printf "%.15g", - d / c}') 

    # make a copy of lro_instrumentAddendum_v04.ti
     if ! awk -v t="$t" '
        /INS-856[01]0_CONSTANT_TIME_OFFSET/ {
            split($0, p, "(")
            split(p[2], v, ")")
            if (sub(/\(.*\)/, sprintf("( %.15g )", v[1] + t))) n++
        }
        { print }
        END { if (n == 0) exit 1 }
    ' "$base_iak" > "$iakfile"; then
        echo "Error: CONSTANT_TIME_OFFSET not updated in $iakfile" >&2
        return 1
    fi

    spiceinit from="$rawfile" shape=user model="$ShapeModel" iak="$iakfile" spksmithed=yes >/dev/null || return 1
   
}


# Echo-correction with trimming 
# Usage: ./echotrimming.sh <file.echo.cub>
echotrimming() {
    local calfile="$1"
    local name side summing left right catlabfile echofile imgfile trfile

    name=$(basename "$calfile" .cal.cub)
    side="${name: -1}" # L or R
    
    imgfile="$imgfolder/${name}E.IMG"
    catlabfile="$catlabfolder/${name}catlab.txt"
    echofile="$cubfolder/${name}.echo.cub"
    trfile="$cubfolder/${name}.tr.cub"

    # echo correction
    lronacecho from="$calfile" to="$echofile" || return 1

    # check if the initial image is summed using catlab
    catlab from="$imgfile" to="$catlabfile" >/dev/null || return 1

    summing=$(awk -F'=' '/CROSSTRACK_SUMMING/ {gsub(/[ \r"]/, "", $2); print $2; exit}' "$catlabfile")

    case "${summing}${side}" in
        1L) left=46; right=26 ;;
        1R) left=26; right=46 ;;
        2L) left=23; right=13 ;;
        2R) left=13; right=23 ;;
        *)
            echo "Error: unexpected summing '$summing' or side '$side' for $echofile" >&2
            return 1 ;;
    esac

    trim from="$echofile" to="$trfile" left="$left" right="$right"
}


# Create backplanes
# Usage: backplanes <file.tr.cub>
backplanes() {
    local trfile="$1"
    local name reducedfile bandsfile mapfile mapbandsfile res

    name=$(basename "$trfile" .tr.cub)
    reducedfile="$cubfolder/${name}.red.cub"
    mapfile="$mapfolder/${name}.map"
    bandsfile="$cubfolder/${name}.bands.cub"
    mapbandsfile="$cubfolder/${name}.bands.map.cub"

    # reduce file size for backplanes by 100x 
    reduce from="$trfile" to="$reducedfile" sscale=10 lscale=10 >/dev/null 2>&1 || return 1

    # create backplanes
    phocube from="$reducedfile" to="$bandsfile" subsolargroundazimuth=yes subspacecraftgroundazimuth=yes || return 1

    res=$(getkey from="$cubfolder/${name}.map.cub" grpname=Mapping keyword=PixelResolution) || return 1

    # create new map with backplanes
    cam2map from="$bandsfile" to="$mapbandsfile" map="$mapfile" pixres=mpp resolution="$(awk -v r="$res" 'BEGIN{print r*10}')" warpalgorithm=forwardpatch patchsize=50 >/dev/null 2>&1 || return 1
   
}


# GeoTiff creation
# Usage: make_geotiff <file.map.cub>
make_geotiff() {
    local mapfile="$1"
    local name 
    local opts=(-of GTiff -ot Float32 --config GDAL_TIFF_INTERNAL_MASK YES -co TILED=YES -co COMPRESS=DEFLATE -co PREDICTOR=3 -co BIGTIFF=IF_SAFER)

    name=$(basename "$mapfile" .map.cub)
    filefolder="$GeoTiffs/$name"

    mkdir -p "$filefolder"

    mapbandsbase="$cubfolder/${name}.band000"

    # main image
    #echo "gdal_translate ${opts[@]} $mapfile $filefolder/$name.tif"
    gdal_translate "${opts[@]}" "$mapfile" "$filefolder/$name.tif" >/dev/null 2>&1 || return 1

    # bands
    # band 1: phase angle
    #echo "gdal_translate ${opts[@]} ${mapbandsbase}1.cub $filefolder/${name}_ph.tif"
    gdal_translate "${opts[@]}" "${mapbandsbase}1.cub" "$filefolder/${name}_ph.tif" >/dev/null 2>&1 || return 1
    # band 2: emission angle
    #echo "gdal_translate ${opts[@]} ${mapbandsbase}2.cub $filefolder/${name}_em.tif"
    gdal_translate "${opts[@]}" "${mapbandsbase}2.cub" "$filefolder/${name}_em.tif" >/dev/null 2>&1 || return 1
    # band 3: incidence angle
    #echo "gdal_translate ${opts[@]} ${mapbandsbase}3.cub $filefolder/${name}_in.tif"
    gdal_translate "${opts[@]}" "${mapbandsbase}3.cub" "$filefolder/${name}_in.tif" >/dev/null 2>&1 || return 1
    # band 4: latitude
    #echo "gdal_translate ${opts[@]} ${mapbandsbase}4.cub $filefolder/${name}_lat.tif"
    gdal_translate "${opts[@]}" "${mapbandsbase}4.cub" "$filefolder/${name}_lat.tif" >/dev/null 2>&1 || return 1
    # band 5: longitude
    #echo "gdal_translate ${opts[@]} ${mapbandsbase}5.cub $filefolder/${name}_lon.tif"
    gdal_translate "${opts[@]}" "${mapbandsbase}5.cub" "$filefolder/${name}_lon.tif" >/dev/null 2>&1 || return 1
    # band 6: sub spacecraft ground azimuth
    #echo "gdal_translate ${opts[@]} ${mapbandsbase}6.cub $filefolder/${name}_scga.tif"
    gdal_translate "${opts[@]}" "${mapbandsbase}6.cub" "$filefolder/${name}_scga.tif" >/dev/null 2>&1 || return 1
    # band 7: sub solar ground azimuth
    #echo "gdal_translate ${opts[@]} ${mapbandsbase}7.cub $filefolder/${name}_sga.tif"
    gdal_translate "${opts[@]}" "${mapbandsbase}7.cub" "$filefolder/${name}_sga.tif" >/dev/null 2>&1 || return 1
    
}

#####


####

# Usage: process_file <file.IMG>
process_file(){
    local f="$1"

    # get file name
    imgfile=$(basename "$f")
    name=${imgfile%E.IMG}

    #################################################################################################################
    # lronac2isis
    # Convert EDR files to ISIS cube files
    #################################################################################################################
    list="$listsfolder/EDR2ISIS.txt"
    touch "$list"
    if ! grep -qxF "$name" "$list"; then
        if lronac2isis from="$f" to="$cubfolder/$name.raw.cub"; then
            echo "$name" >> "$list"
        else
            echo "[FAILED] $imgfile (lronac2isis)"
            return 1
        fi
    fi

    #################################################################################################################
    # lighttimecorrection
    # Attach SPICE data and light-time correction
    #################################################################################################################
    list="$listsfolder/LTcorr.txt"
    touch "$list"
    # TODO: update this:
    ShapeModel="$GLD100_model"
    if ! grep -qxF "$name" "$list"; then
        if lighttimecorrection "$cubfolder/$name.raw.cub" "$ShapeModel"; then
            echo "$name" >> "$list"
        else
            echo "[FAILED] $imgfile (lighttimecorrection)"
            return 1
        fi
    fi

    #################################################################################################################
    # lronaccal
    # Radiometric calibration
    #################################################################################################################
    list="$listsfolder/RadCal.txt"
    touch "$list"
    if ! grep -qxF "$name" "$list"; then
        if lronaccal from="$cubfolder/$name.raw.cub" to="$cubfolder/$name.cal.cub"; then
            echo "$name" >> "$list"
        else
            echo "[FAILED] $imgfile (lronaccal)"
            return 1
        fi
    fi

    #################################################################################################################
    # lronacecho
    # Echo-correction with trimming
    #################################################################################################################
    list="$listsfolder/EchoTrim.txt"
    touch "$list"
    if ! grep -qxF "$name" "$list"; then
        if echotrimming "$cubfolder/$name.cal.cub"; then
            echo "$name" >> "$list"
        else
            echo "[FAILED] $imgfile (lronacecho)"
            return 1
        fi
    fi

    #################################################################################################################
    # cam2map
    # Convert to map projection
    #################################################################################################################
    list="$listsfolder/MapProj.txt"
    touch "$list"
    if ! grep -qxF "$name" "$list"; then
        
        # create .lis file for mosrange
        echo "$cubfolder/$name.tr.cub" > "$mosrangefolder/$name.lis"

        # equirectangular or orthometric
        if mosrange fromlist="$mosrangefolder/$name.lis" to="$mapfolder/$name.map" projection=TransverseMercator >/dev/null 2>&1 &&
        #if mosrange fromlist="$mosrangefolder/$name.lis" to="$mapfolder/$name.map" projection=equirectangular >/dev/null 2>&1 &&
        cam2map from="$cubfolder/$name.tr.cub" to="$cubfolder/$name.map.cub" map="$mapfolder/$name.map" pixres=map warpalgorithm=forwardpatch patchsize=50 >/dev/null 2>&1; then
            echo "$name" >> "$list"
        else
            echo "[FAILED] $imgfile (cam2map)"
            return 1
        fi
    fi

    #################################################################################################################
    # backplanes
    # Create backplanes
    #################################################################################################################
    list="$listsfolder/Backplanes.txt"
    touch "$list"
    
    # create .lis file for mosrange
    echo "$cubfolder/${name}_red.tr.cub" > "$mosrangefolder/${name}_red.lis"

    if ! grep -qxF "$name" "$list"; then
        if backplanes "$cubfolder/$name.tr.cub"; then
            echo "$name" >> "$list"
        else
            echo "[FAILED] $imgfile (backplanes)"
            return 1
        fi
    fi

    #################################################################################################################
    # explode
    # Separate out backplanes bands
    #################################################################################################################
    list="$listsfolder/Explode.txt"
    touch "$list"
    if ! grep -qxF "$name" "$list"; then
        if explode from="$cubfolder/${name}.bands.map.cub" to="$cubfolder/${name}"; then
            echo "$name" >> "$list"
        else
            echo "[FAILED] $imgfile (explode)"
            return 1
        fi
    fi

    #################################################################################################################
    # geotiff
    # Create GeoTiffs
    #################################################################################################################
    list="$listsfolder/GeoTiffs.txt"
    touch "$list"
    if ! grep -qxF "$name" "$list"; then
        if make_geotiff "$cubfolder/${name}.map.cub"; then
            echo "$name" >> "$list"
        else
            echo "[FAILED] $imgfile (geotiff)"
            return 1
        fi
    fi
    


}




main(){

    # make folders
    mkdir -p "$datafolder"
    mkdir -p "$lockfolder" "$listsfolder" "$cubfolder" "$xtrafiles" "$GeoTiffs" "$catlabfolder"
    mkdir -p "$mosrangefolder" "$iakfolder" "$camptfolder" "$mapfolder"
    
    processed=0 failed=0

    # list of files that have finished the full pipeline
    donelist="$listsfolder/GeoTiffs.txt"
    touch "$donelist"

    # build list of .IMG files not yet in GeoTiffs.txt
    allfiles=("$imgfolder"/*E.IMG)
    pending=()
    for f in "${allfiles[@]}"; do
        name=$(basename "$f" E.IMG)
        grep -qxF "$name" "$donelist" || pending+=("$f")
    done

    total=${#pending[@]}
    echo "${#allfiles[@]} .IMG files found, $total not yet processed"
    i=0

    for f in "${pending[@]}"; do
        i=$((i+1))
        name=$(basename "$f" E.IMG)

        # skip if another instance has claimed this file
        mkdir "$lockfolder/$name" 2>/dev/null || continue

        echo "Processing $(basename "$f") [$i/$total]"
        if process_file "$f"; then
            echo "      [PROCESSED] $imgfile"
            processed=$((processed+1))
        else
            failed=$((failed+1))
        fi

    done

    echo "Done: $processed processed, $failed failed"

}

main "$@"
