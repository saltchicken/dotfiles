return {
  {
    "saltchicken/search-replace.nvim",
    cmd = "SearchReplace",
    keys = {
      {
        "<leader>ai",
        function()
          require("search_replace.ui").open_input()
        end,
        desc = "Open Search Replace Apply Box",
      },
    },
    opts = {},
  },
}
