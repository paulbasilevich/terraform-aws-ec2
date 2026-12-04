#!/usr/bin/env bash
# zrl -> .../terraform_backend.sh

temp_file_prefix="tempf_"
trap 'for tf in $( . ws "$temp_file_prefix" ); do rm -f "${tf#*=}"; done' EXIT

mode="${1}"
if [[ -z "$mode" ]]; then
    echo "Terraform backend handler (alias zrl)."
    echo "Usage:    zrl <mode> -- where "mode" is: r[emote_state] | l[ocal_state] | v[iew_state_source]"
    exit 1
fi

home="$( pwd )"
mode="${mode::1}"
mode="${mode,,}"
# Check if the script is called from init.sh or command line
called_from="$( basename "$( ps -o command= $PPID | awk '{print $2}' )" )"

# Use ".ft" instead of ".tf" to preclude early warning for "terraform init"
infra_source="$(
    find . -type f '(' -name "*.ft" -o -name "*.tf" ')' \
  -exec egrep -l -e "^[[:space:]]+backend[[:space:]]+\"s3\"[[:space:]]+{" "{}" \; \
  2> /dev/null \
  | head -1\
  )"

if [[ -z "$infra_source" ]]; then
    echo "Backend definitions file (e.g., backend.tf) not found."
	exit 1
fi

state_type="$( basename "$infra_source" )"
state_type="${state_type##*.}" # Yields "ft" or "tf"
case $mode in
    "r") state_mode="Remote" ;;
    "l") state_mode="Local"  ;;
    "v") case "$state_type" in
            "tf") state_mode="Remote" ;;
               *) state_mode="Local"  ;;
         esac
         ;;
esac


for x in bucket key region
do
	eval $( echo "$x=$( sed -E -n "\~^[[:space:]]*$x[[:space:]]+=[[:space:]]+\"[^\"]+\"~p" "$infra_source" \
		| cut -d\" -f2 )" )
done

tfstate_file="$( basename "$key" )"
backend_folder="$( dirname "$key" )"
if [[ "$backend_folder" == "." ]]; then unset backend_folder; fi

key_name="LockID"
capacity_units=5	# default in AWS console UI

case "$mode" in
	"r") # Initialize s3 bucket vvvvv
         if [[ "$state_type" == "ft" ]]; then
             echo "Setting up the infrastructure for remote state ..."
             aws s3api create-bucket --bucket "$bucket" --region "$region" > /dev/null
             # vvv Reinstate output for details: => "... # > /dev/null  vvv
             printf "Bucket name: %s\n" "$( aws s3api list-buckets | jq -r '.Buckets[]|.Name' )" > /dev/null
             if [[ -n "$backend_folder" ]]; then
                aws s3api put-object --bucket "$bucket" --key "$backend_folder" > /dev/null
             fi
             # vvv Reinstate output for details: => "... # > /dev/null  vvv
             printf "Created %s %s\tSize: %s\t\tKey: %s\n" $( aws s3 ls "s3://$bucket" \
                 | awk '{print $1, $2, $3, $4}' ) > /dev/null

             # Skip "terraform init" if this script is called from init.sh
             # Otherwise, run "terraform init" assuming toggle belween local and remote state
             if [[ "$called_from" != "init.sh" ]]; then
                 backend_name="$( basename "$infra_source" )"
                 [[ -s "${infra_source}" ]] && mv "${infra_source}" "${home}/${backend_name%.*}.tf"
                 # vvv Reinstate output for details: => "... # > /dev/null  vvv
                 terraform init -migrate-state -force-copy > /dev/null
             fi
         fi
		 echo "$state_mode state is in effect"
         ;;
	"l") # Reinstate local state:
        if [[ "$state_type" == "tf" || "$called_from" == "init.sh" ]]; then
             apex="$( dirname "$( dirname "$( realpath "$0" )" )" )"
             target_name="$( basename "$infra_source" )"
             cd "$home"
             [[ -s "${target_name}" ]] && mv "${target_name}" "$apex/${target_name%.*}.ft"
             prev_workspace="$( terraform workspace show )"
             # vvv Reinstate output for details: => "... # > /dev/null  vvv
             terraform init -migrate-state -force-copy > /dev/null
             this_workspace="$( terraform workspace show )"
             if [[ "$this_workspace" != "$prev_workspace" ]]; then
                 terraform workspace select default
                 terraform workspace new "$prev_workspace"
             fi

             # Delete s3 bucket vvvvv
             aws s3 rm "s3://$bucket" --recursive > /dev/null 2>&1
             aws s3api delete-bucket --bucket "$bucket" 2> /dev/null
             # vvv Reinstate output for details: => "... # > /dev/null  vvv
             aws s3api list-buckets | jq -r '.Buckets' | sed -e "s~^\[\]$~No buckets found.~" > /dev/null
         fi
         echo "$state_mode state is in effect"
		 ;;
	"v") # "cat" the state file vvvvv
         this_workspace="$( terraform workspace show )"
         case "$this_workspace" in
            "default") case "$state_type" in
                        "tf") show_key="$key" ;;
                           *) show_key="$( basename "$key" )" ;; # evaluates to $state_file_name from init.sh
                       esac
                       ;;
                    *) case "$state_type" in
                        "tf") show_key="env:/$this_workspace/$key" ;;
                        *) show_key="./terraform.tfstate.d/$this_workspace/$( basename "$key" )" ;;
                       esac
                       ;;
         esac

         printf "%s state\tWorkspace: \"%s\"\n\x1b[4m%s\x1b[0m\n" "$state_mode" "$this_workspace" "$show_key:"
         #                                      [4m - underscore style
         sleep 4
         # seq -s "-" $(( ${#show_key} + 1 )) | tr -d '[:digit:]'

         no_state_msg="Unavailable at this time."
         case "$state_type" in
             "tf") aws s3 cp "s3://$bucket/$show_key" - 2> /dev/null | more
                   if [[ $? -ne 0 ]]; then
                      echo "$no_state_msg"
                   fi
                   ;;
                *) if [[ -s "$show_key" ]]; then
                      more "$show_key"
                   else
                      echo "$no_state_msg"
                   fi
                   ;;
         esac
		 ;;

      *) echo "Supported: r(emote_state), l(ocal_state), v(iew_state). \"$1\" unsupported."
		 ;;
esac

