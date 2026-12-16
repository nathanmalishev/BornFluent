

# Overview

I want to make a language app (Chinese mandarin only for the moment). The first iteration will be a liveview elixir app, focusing on mobile support.

# Wanted Features
- Simple home page with large images for library of selected stories
- Home page you can filter stories based learning level (HSK0, HSK1, HSK2, etc)
- Listening to stories, after clicking on a story you come to a story reader. You can configure what you see on this page. Whether you see just Chinese, Pinyin, or English. You can play the audio, and the audio highlights each word as it moves along. Again this should be configurable.
- Highly configurable (text size, readback speed, etc)
- Supports Signing in via username/password
- Grade each word into a HSK word
- Have flash cards to practice words
- During story time mark words as learned/need to practice


# Technicals
- For simple home page hopefully we can pull in from an opensource library of drawn home made looking cards
- liveview / elixir /phoenix app. 
- SQL Lite database
- Uses tailscale CSS
- Uses OBAN for any job processing. Generating stories etc
- For the different HSK levels you need an ability to grade stories, or a collection of english/chinese words into a HSK grade. 

# Extended Features
- Customise tailored stories: Users can submit via text or photo via phone an image of their latest lesson or vocab words they need to learn. We will then parse this image, and extract all the english/chinese words out of it. Then generate a story using generative AI trying to only use the words provided if given enough (if not given enough we ask them to confirm what HSK level they want, then we generate a story with repetivieness for what ever they passed in). Then we use Amazon S3 Polly or something similar to generate the audio file for the story.
- Listen/Talk about the story: We pre-prompt an talking AI agent about the story and HSK level and set it up with gaurd rails. Then we have it talk to the student about the story at an appropiate HSK level


# Story generation
- You will generate treemaps of different HSK levels, not just words but also communication styles, and phrases etc. Then you will generate 10 stories for each level, also the corresponding audio from using Amazon S3 or similar.
